#!/bin/bash
# Homebrew の直接導入分を照合する。削除や更新は行わない。
set -euo pipefail
export LC_ALL=C HOMEBREW_NO_AUTO_UPDATE=1
manifest="$(cd "$(dirname "$0")/.." && pwd)/Brewfile"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

report() {
    if [ -s "$2" ]; then
        printf '\n%s\n' "$1"
        sed 's/^/  /' "$2"
    fi
}

for kind in formula cask; do
    # brew list は tap 名を付けずに返すため、Brewfile 側の owner/tap/ を落として揃える。
    brew bundle list --file="$manifest" "--$kind" | sed 's#.*/##' | sort -u > "$tmp/wanted"
    brew list "--$kind" -1 | sort -u > "$tmp/all"
    # 改名後の cask は旧名と新名が同じディレクトリを指すことがある。
    if [ "$kind" = cask ]; then
        room=$(brew --caskroom)
        for list in wanted all; do
            while IFS= read -r name; do
                if [ -L "$room/$name" ] && [ -d "$room/$name" ]; then
                    (cd -P "$room/$name" && basename "$PWD")
                else
                    echo "$name"
                fi
            done < "$tmp/$list" | sort -u > "$tmp/normalized"
            mv "$tmp/normalized" "$tmp/$list"
        done
    fi
    comm -23 "$tmp/wanted" "$tmp/all" > "$tmp/missing"
    report "未導入の $kind (Brewfile に記載あり)" "$tmp/missing"

    if [ "$kind" = formula ]; then
        brew list --formula --installed-on-request -1 | sort -u > "$tmp/direct"
    else
        cp "$tmp/all" "$tmp/direct"
    fi
    comm -13 "$tmp/wanted" "$tmp/direct" > "$tmp/extra"
    report "Brewfile 未記載の $kind (要確認)" "$tmp/extra"
done
