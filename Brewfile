# macOS ローカル環境全体 (CLI ツール + GUI cask) 向けの宣言的パッケージリスト。
# .devcontainer/devcontainer.json の onCreateCommand (apt-get) とはパッケージマネージャー
# (brew vs apt)・対象環境 (macOS vs Linux コンテナ)・目的が異なるため意図的に別管理しており、
# 共有マニフェスト化はしない (パッケージ名が brew/apt で一致するとも限らない)。

# ─── Core CLI Tools ───
brew "chezmoi"
brew "gh"
brew "ghq"
brew "fzf"
brew "direnv"
brew "zoxide"
brew "jq"
brew "ripgrep"
brew "fd"
brew "bat"
brew "eza"
brew "mas"

# ─── Runtime Manager ───
brew "mise"

# ─── Development Tools ───
# GNU 版の基本コマンド (gtimeout 等)。macOS 標準の BSD 版に無い timeout を、
# プロジェクトの mise タスクや Claude Code フックが「あれば使う」形で利用している。
brew "coreutils"
# シェルスクリプトの静的検査。scripts/check-templates.sh (push 前の検証) が使う。
brew "shellcheck"

# ─── Security ───
brew "clamav"

# ─── Cloud ───
# EC2 への SSH は Session Manager 経由 (aws ssm start-session) で行うため
# awscli と session-manager-plugin をセットで入れる。
brew "awscli"

if OS.mac?
  # ─── Essentials ───
  cask "1password"
  cask "1password-cli"
  cask "raycast"

  # ─── Terminals & Editors ───
  cask "ghostty"
  cask "warp"
  cask "visual-studio-code"
  cask "cursor"

  # ─── Browsers ───
  cask "arc"
  cask "thebrowsercompany-dia"
  cask "google-chrome"
  # chromium は 2026-09-01 に Homebrew cask 側で disable 予定
  # (fails_gatekeeper_check)。宣言してもその後の brew bundle が
  # 時限爆弾的に失敗するため、Brewfile管理には含めない
  # (Codex review PR #102 で指摘)。

  # ─── Communication ───
  cask "slack"
  cask "discord"

  # ─── Productivity ───
  cask "notion"
  cask "notion-calendar"
  cask "notion-mail"

  # ─── Dev Infrastructure ───
  cask "orbstack"
  cask "cloudflare-warp"
  cask "tailscale-app"
  cask "session-manager-plugin"

  # ─── Creative / Media ───
  cask "screen-studio"
  cask "cleanshot"
  cask "inkscape"

  # ─── AI ───
  cask "chatgpt"
  cask "claude"

  # ─── Input ───
  cask "aqua-voice"
  cask "typeless"
  cask "karabiner-elements"

  # ─── Other ───
  cask "thunderbird"

  # ─── Homebrew で入れられないアプリ (手動で導入する) ───
  # AI Usage (com.burakgon.aiusage): cask が無い。
  # Cross Recorder: tktcorporation/cross-recorder の GitHub Releases から入れる。
  # Company Portal: 会社の端末管理 (Microsoft Intune) 用。

  # ─── Mac App Store ───
  # mas install requires App Store sign-in
  mas "Xcode", id: 497799835
end
