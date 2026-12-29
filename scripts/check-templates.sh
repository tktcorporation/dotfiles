#!/bin/bash
# chezmoi テンプレートを実際に展開して検証する。CI (validate.yml) とローカルで同じものを走らせる。
#
#   bash scripts/check-templates.sh
#
# 検証内容:
#   1. 全 .tmpl をテスト用データで展開する。エラーは握りつぶさず失敗扱い
#      (以前の CI は「未定義関数」だけを拾い、構文エラーやデータ欠落は素通りしていた)
#   2. 展開後のシェルスクリプト (*.sh.tmpl) に bash -n と shellcheck をかける
#   3. .chezmoi.yaml.tmpl は op と mise (sops) に依存するため、偽物を PATH 先頭に置いて chezmoi init を模擬し、
#      アカウントの選択ごとに git と ssh の切り替え結果を確認する
#   4. run_after_ensure-signing-key を偽の op / ssh-add で動かし、agent.toml への追記を確認する
#
# 4 以外では、macOS 専用のスクリプトは `{{ if eq .chezmoi.os "darwin" }}` で囲っているので、
# 中身まで検証するには macOS で実行する必要がある (Linux だと空に展開されて素通りする)。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# 利用者の ~/.config/chezmoi や実行中の chezmoi (state のロック) に影響されないよう隔離する。
: > "$WORK/chezmoi.yaml"
CHEZMOI=(chezmoi --source "$ROOT" --config "$WORK/chezmoi.yaml" --persistent-state "$WORK/state.boltdb")
TEST_DATA='{"name":"CI User","email":"ci@example.com","signingkey":"ssh-ed25519 AAAATEST ci","gitAccounts":[
  {"id":"primary","name":"account-a","email":"ci@example.com","signingkey":"ssh-ed25519 AAAATEST ci","opAccount":"example.1password.com","owners":["org-a"]},
  {"id":"secondary","name":"account-b","email":"ci2@example.com","signingkey":"ssh-ed25519 AAAATEST2 ci","opAccount":"my.1password.com","owners":["org-b"]}]}'

errors=0
fail() {
    echo "::error::$*"
    errors=$((errors + 1))
}

if [[ "$(uname -s)" != "Darwin" ]]; then
    echo "WARN: macOS 以外では darwin 向けテンプレートが空に展開されるため、検証が不完全になります" >&2
fi

# ── 1 & 2. 通常テンプレートの展開とシェルスクリプトの検査 ──────────
checked=0
while IFS= read -r -d '' tmpl; do
    rel="${tmpl#"$ROOT"/}"
    [[ "$rel" == ".chezmoi.yaml.tmpl" ]] && continue
    out="$WORK/rendered/${rel%.tmpl}"
    mkdir -p "$(dirname "$out")"
    if ! "${CHEZMOI[@]}" execute-template --override-data "$TEST_DATA" < "$tmpl" > "$out" 2> "$WORK/err"; then
        fail "$rel: テンプレートの展開に失敗しました"
        sed 's/^/    /' "$WORK/err"
        continue
    fi
    if [[ "$rel" == *.sh.tmpl ]]; then
        bash -n "$out" 2> "$WORK/err" || { fail "$rel: 展開後のシェルスクリプトに構文エラーがあります"; sed 's/^/    /' "$WORK/err"; }
        # SC1091: source 先 (bootstrap-lib.sh) を絶対パスで読むため shellcheck が辿れない。情報レベルなので除外。
        shellcheck -e SC1091 "$out" || fail "$rel: shellcheck の指摘があります"
    fi
    checked=$((checked + 1))
done < <(find "$ROOT" \( -path "$ROOT/.git" -o -path "$ROOT/.claude/worktrees" \) -prune -o -name '*.tmpl' -print0)

# 除外条件の誤りなどで 1 件も検査していないのに成功扱いになるのを防ぐ
# (.claude/worktrees 配下で実行すると、パス全体へのマッチで全件除外されたことがある)。
[ "$checked" -gt 0 ] || fail "検査対象のテンプレートが 1 件も見つかりませんでした"

# 素のスクリプト (テンプレートではないもの) も同じ基準で検査する。
for f in "$ROOT/setup.sh" "$ROOT/scripts/bootstrap-lib.sh" "$ROOT/scripts/check-templates.sh"; do
    bash -n "$f" || fail "${f#"$ROOT"/}: 構文エラーがあります"
    shellcheck -x "$f" || fail "${f#"$ROOT"/}: shellcheck の指摘があります"
done

# ── 3. .chezmoi.yaml.tmpl (chezmoi init) の模擬 ────────────────────
# 復号鍵が無い CI でも動くよう、偽の mise (sops) がテスト用のアカウントを返し、偽の op がアイテム ID を埋めた鍵を返す。
mkdir -p "$WORK/bin"
cat > "$WORK/bin/op" <<'EOF'
#!/bin/sh
echo "ssh-ed25519 KEY-$3"
EOF
cat > "$WORK/bin/mise" <<'EOF'
#!/bin/sh
cat <<'YAML'
gitAccounts:
  - {name: account-a, email: a@example.com, owners: org-a, opAccount: a.1password.com, opItem: item-a}
  - {name: account-b, email: b@example.com, owners: org-b org-b2, opAccount: b.1password.com, opItem: item-b}
YAML
EOF
chmod +x "$WORK/bin/op" "$WORK/bin/mise"

# 選んだアカウントごとに init し、できた設定で git と ssh の切り替え結果を確かめる。
# $1: 選択 (/ 区切り)  $2: org-a での名前  $3: org-b と org-b2 での名前
check_accounts() {
    local label="accounts=$1" dir="$WORK/accounts/${1//\//+}" repo url owner expected name host key src
    mkdir -p "$dir/.ssh"
    if ! PATH="$WORK/bin:$PATH" "${CHEZMOI[@]}" execute-template --init --promptMultichoice "Git accounts=$1" \
            < "$ROOT/.chezmoi.yaml.tmpl" > "$dir/chezmoi.yaml" 2> "$WORK/err"; then
        fail "$label: chezmoi init の模擬に失敗しました"
        sed 's/^/    /' "$WORK/err"
        return
    fi
    for src in dot_gitconfig:.gitconfig dot_gitconfig.primary:.gitconfig.primary dot_gitconfig.secondary:.gitconfig.secondary private_dot_ssh/private_config:config \
            private_dot_ssh/github-primary.pub:.ssh/github-primary.pub private_dot_ssh/github-secondary.pub:.ssh/github-secondary.pub; do
        chezmoi --source "$ROOT" --config "$dir/chezmoi.yaml" --persistent-state "$WORK/state.boltdb" \
            execute-template < "$ROOT/${src%%:*}.tmpl" > "$dir/${src#*:}" || fail "$label: ${src%%:*} の展開に失敗しました"
    done
    for url in {https://github.com/,git@github.com:,ssh://git@github.com/}{org-a,org-b,org-b2}/x.git; do
        owner="$(basename "${url%/x.git}")"
        owner="${owner##*:}"
        expected="$3"
        [ "$owner" = org-a ] && expected="$2"
        repo="$dir/repo"
        rm -rf "$repo"
        git init -q "$repo"
        git -C "$repo" remote add origin "$url"
        name="$(HOME="$dir" GIT_CONFIG_NOSYSTEM=1 git -C "$repo" config user.name)"
        [ "$name" = "$expected" ] || fail "$label: $url の名前が $name です (期待: $expected)"
        # 選んだアカウントの owner は SSH に書き換わり、その接続先に同じアカウントの鍵が割り当たる。
        host="$(HOME="$dir" GIT_CONFIG_NOSYSTEM=1 git -C "$repo" remote get-url origin | sed -nE 's#^(ssh://)?git@([^:/]+)[:/].*#\2#p')"
        [ -n "$host" ] || continue
        # 選んでいないアカウントの owner は、既定のアカウントで接続する。
        key="$(ssh -F "$dir/config" -G "$host" 2>/dev/null | awk '$1 == "identityfile" {print $2}')"
        [ "$(cat "$dir/.ssh/${key##*/}")" = "ssh-ed25519 KEY-item-${expected#account-}" ] \
            || fail "$label: $url の SSH 鍵が違います ($key)"
        [ "$(HOME="$dir" GIT_CONFIG_NOSYSTEM=1 git -C "$repo" config user.signingkey)" = "ssh-ed25519 KEY-item-${expected#account-}" ] \
            || fail "$label: $url の署名鍵が違います"
    done
}
# 鍵が取れないときは、署名なしの設定を作らずに止まる。
mkdir -p "$WORK/bin-missing"
cp "$WORK/bin/mise" "$WORK/bin-missing/mise"
cat > "$WORK/bin-missing/op" <<'EOF'
#!/bin/sh
[ "$3" = item-b ] || echo "ssh-ed25519 KEY-$3"
EOF
chmod +x "$WORK/bin-missing/op"
if PATH="$WORK/bin-missing:$PATH" "${CHEZMOI[@]}" execute-template --init --promptMultichoice "Git accounts=account-a/account-b" \
        < "$ROOT/.chezmoi.yaml.tmpl" > /dev/null 2>&1; then
    fail ".chezmoi.yaml.tmpl: SSH 鍵を取得できないのに成功しました"
fi

check_accounts account-a account-a account-a
check_accounts account-b account-b account-b
check_accounts account-a/account-b account-a account-b

# tktcorporation を持つアカウントは、2 番目でも既定になる。SSH の接続先の割り当ては変わらない。
sed 's/owners: org-b org-b2/owners: org-b org-b2 tktcorporation/' "$WORK/bin/mise" > "$WORK/mise-default"
cp "$WORK/mise-default" "$WORK/bin/mise"
check_accounts account-a/account-b account-a account-b
dir="$WORK/accounts/account-a+account-b"
"${CHEZMOI[@]}" --config "$dir/chezmoi.yaml" execute-template \
    < "$ROOT/dot_config/git/executable_confirm-identity.sh.tmpl" > "$dir/confirm.sh"
shellcheck "$dir/confirm.sh" || fail "confirm-identity: shellcheck の指摘があります"

# $1: リモートの URL (空ならリモート無し)  $2: 期待する名前  $3: pass か block
check_identity() {
    local repo="$dir/identity" name result=pass
    rm -rf "$repo"
    git init -q "$repo"
    [ -z "$1" ] || git -C "$repo" remote add origin "$1"
    name="$(HOME="$dir" GIT_CONFIG_NOSYSTEM=1 git -C "$repo" config user.name)"
    [ "$name" = "$2" ] || fail "identity: ${1:-リモート無し} の名前が $name です (期待: $2)"
    (cd "$repo" && HOME="$dir" GIT_CONFIG_NOSYSTEM=1 sh "$dir/confirm.sh" 2>"$WORK/err") || result=block
    [ "$result" = "$3" ] || fail "identity: ${1:-リモート無し} が $result です (期待: $3)"
}
check_identity "" account-b pass
check_identity /tmp/local.git account-b pass
check_identity git@github.com:org-a/x.git account-a pass
check_identity git@github-secondary:tktcorporation/x.git account-b pass
check_identity https://github.com/Org-B/x account-b pass
check_identity git@github.com:someone/x.git account-b block
check_identity https://example.com/org-a/x.git account-b block
check_identity https://user:secret-token@github.com/someone/x.git account-b block
! grep -q secret-token "$WORK/err" || fail "identity: 認証情報が表示されます"
# 2 番目が既定のこの構成では org-a が既定でない。includeIf が効かない書き方は止める。
check_identity git@github.com:Org-A/x.git account-b block
check_identity git://github.com/org-a/x.git account-b block
check_identity ssh://git@ssh.github.com:443/tktcorporation/x.git account-b pass
check_identity https://GitHub.com/org-b/x account-b pass
check_identity https://github.com/someone/x.git account-b block
git -C "$dir/identity" config identity.confirmed true
(cd "$dir/identity" && HOME="$dir" GIT_CONFIG_NOSYSTEM=1 sh "$dir/confirm.sh") || fail "identity: 許可した後も止まります"

# 設定のフックから実際に呼ばれることを確かめる (対応していない git では省く)。
if [ "$(printf '2.54\n%s\n' "$(git version | awk '{print $3}')" | sort -V | head -n 1)" = 2.54 ]; then
    mkdir -p "$dir/.config/git"
    cp "$dir/confirm.sh" "$dir/.config/git/confirm-identity.sh"
    chmod +x "$dir/.config/git/confirm-identity.sh"
    git -C "$dir/identity" config --unset identity.confirmed
    if HOME="$dir" GIT_CONFIG_NOSYSTEM=1 git -C "$dir/identity" -c commit.gpgsign=false commit -q --allow-empty -m x 2>"$WORK/err"; then
        fail "identity: git commit がフックで止まりません"
    fi
    grep -q 'コミットを止めました' "$WORK/err" || fail "identity: フック以外の理由で失敗しました"
else
    echo "WARN: git 2.54 未満のため、設定のフックからの呼び出しは確認しません" >&2
fi

# ── 4. run_after_ensure-signing-key の動作 ─────────────────────────
# 利用者の agent.toml に書き足すスクリプトなので、構文だけでなく結果も確かめる。
# 偽の ssh-add は、agent.toml に鍵の ID があるときだけ鍵を返す (1Password の動きの代わり)。
# os を darwin に固定して展開するので、macOS 以外でも中身を検証できる。
SIGN="$WORK/sign"
mkdir -p "$SIGN/bin"
ssh-keygen -q -t ed25519 -N '' -C '' -f "$SIGN/key"
SIGN_FP="$(ssh-keygen -lf "$SIGN/key.pub" | awk '{print $2}')"
cat > "$SIGN/bin/ssh-add" <<EOF
#!/bin/sh
grep -qs test-item-id "\$HOME/.config/1Password/ssh/agent.toml" && echo "256 $SIGN_FP test (ED25519)" && exit 0
exit 1
EOF
cat > "$SIGN/bin/op" <<EOF
#!/bin/sh
echo '[{"id":"other-id","vault":{"id":"other-vault"},"additional_information":"SHA256:other"},
       {"id":"test-item-id","vault":{"id":"test-vault-id"},"additional_information":"$SIGN_FP"}]'
EOF
chmod +x "$SIGN/bin/ssh-add" "$SIGN/bin/op"
"${CHEZMOI[@]}" execute-template --override-data "{\"chezmoi\":{\"os\":\"darwin\"},\"signingkey\":\"$(cat "$SIGN/key.pub")\"}" \
    < "$ROOT/run_after_ensure-signing-key.sh.tmpl" > "$SIGN/script.sh"
run_sign() { HOME="$SIGN/home" PATH="$SIGN/bin:$PATH" /bin/bash "$SIGN/script.sh"; }

grep -q WARN <<<"$(run_sign)" || fail "ensure-signing-key: 鍵が見えないのに警告が出ません"
[ ! -e "$SIGN/home/.config" ] || fail "ensure-signing-key: agent.toml が無いのに作成しました"

mkdir -p "$SIGN/home/.config/1Password/ssh"
AGENT_TOML="$SIGN/home/.config/1Password/ssh/agent.toml"
printf '[[ssh-keys]]\nvault = "Example"\n' | tee "$SIGN/before.toml" > "$AGENT_TOML"
run_sign && run_sign
[ "$(head -n 2 "$AGENT_TOML")" = "$(cat "$SIGN/before.toml")" ] || fail "ensure-signing-key: 既存の設定が変わりました"
[ "$(grep -c '^item = "test-item-id"$' "$AGENT_TOML")" -eq 1 ] || fail "ensure-signing-key: 署名の鍵の設定が 1 件になりません"
grep -qx 'vault = "test-vault-id"' "$AGENT_TOML" || fail "ensure-signing-key: 保管庫の ID が書かれていません"

if [ "$errors" -gt 0 ]; then
    echo "::error::$errors 件の問題が見つかりました"
    exit 1
fi
echo "All templates rendered and checked"
