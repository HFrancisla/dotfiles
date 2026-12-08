# 基础
alias vim="nvim"
alias zshcfg="chezmoi edit ~/.config/zsh/.zshrc"
alias aliascfg="chezmoi edit ~/.config/zsh/alias.zsh"
# 以全新的 Zsh 进程加载 .zshenv 与 .zshrc，避免重复注册插件 hooks。
alias reload='exec env -u ZDOTDIR zsh'

# 完整接管 Oh My Zsh 的文件列表别名。
unalias lsa 2>/dev/null || true
alias ls='eza --classify=auto --icons=auto --group-directories-first --time-style=iso'
alias l='ls'
alias ll='ls --long --header'
alias la='ll --all'
alias lt='ls --tree --level=2'
alias grep="grep --color=auto"

alias -s {txt,md,json,yaml,yml,conf,ini}="$EDITOR"
alias -s {c,cpp,py,js,ts,go,java,html,css}="$EDITOR"
alias -s zip="unzip -l"
alias -s {tar,tgz}="tar -tvf"

# 包管理
if command -v pacman &> /dev/null; then
    alias pacin='sudo pacman -S --needed'
    alias pacup='sudo pacman -Syu'
fi

if command -v yay &> /dev/null; then
    # AUR 构建固定使用系统工具链。
    alias yay='PATH=/usr/bin:$PATH yay'
    alias makepkg='PATH=/usr/bin:$PATH makepkg'
    alias yayin='yay -S --needed'
fi

# Git
alias gcl1="git clone --depth=1"
alias gundo="git reset HEAD~1 --mixed"
alias gtree="git log --graph --abbrev-commit --decorate --format=format:'%C(bold blue)%h%C(reset) - %C(bold green)(%ar)%C(reset) %C(white)%s%C(reset) %C(dim white)- %an%C(reset)%C(bold yellow)%d%C(reset)' --all"

# Python
alias ur='uv run'

# Docker
if command -v docker &> /dev/null; then
    alias dps="docker ps --format 'table {{.ID}}\t{{.Names}}\t{{.Status}}\t{{.Image}}'"
    alias dstopall='docker ps -q | xargs -r docker stop'
    alias dprune="docker system prune -a"
fi

if command -v docker &>/dev/null && docker compose version &>/dev/null; then
    alias dco="docker compose"
    alias dcup="docker compose up -d"
    alias dcdn="docker compose down"
    alias dclg="docker compose logs -f"
fi
