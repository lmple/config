# WSL2 (README, "WSL2"): Windows Alacritty starting wsl.exe sets TERM on the
# Windows side only (WSLENV doesn't carry it), so zsh started with none, or
# "dumb", and everything after fell back to a dumb terminal. First, before
# oh-my-zsh, starship and zellij read it. Emacs's own shells and TRAMP set
# TERM=dumb on purpose (with INSIDE_EMACS), so they keep it.
if [[ -o interactive && -t 1 && -z "${INSIDE_EMACS:-}" &&
      ( -z "${TERM:-}" || "$TERM" == dumb ) &&
      -r /proc/sys/kernel/osrelease && "$(</proc/sys/kernel/osrelease)" == *[Mm]icrosoft* ]]; then
    export TERM=xterm-256color
fi

# macOS: Homebrew's tools (starship, zellij, its bash 5) ahead of macOS's
# own, before anything below runs them
[[ -x /opt/homebrew/bin/brew ]] && eval "$(/opt/homebrew/bin/brew shellenv)"

# Path to Oh My Zsh installation
export ZSH="$HOME/.oh-my-zsh"

# Disable oh-my-zsh theme (using starship instead)
ZSH_THEME=""

# Enable plugins
plugins=(
    aws
    emacs
    extract
    git
    history
    zsh-autosuggestions
    zsh-syntax-highlighting
)

# The active theme for zsh-syntax-highlighting, grouped by role (the roles
# follow catppuccin/zsh-syntax-highlighting's). Commands take the function
# colour, options the constants, strings the strings, as in Emacs. Set
# before oh-my-zsh loads the plugin, whose defaults only fill unset styles.
ZSH_HIGHLIGHT_HIGHLIGHTERS=(main cursor)
typeset -gA ZSH_HIGHLIGHT_STYLES
() {
    # Its role colours (local fg=..., comment=...): theme/build.py writes them
    # from the active palette next to this file, whose link is resolved
    local colours=${${(%):-%x}:A:h}/zsh-theme.zsh
    if [[ ! -r $colours ]]; then
        print -u2 "zshrc: no $colours, run theme/build.py; no syntax colours"
        return
    fi
    source "$colours"
    ZSH_HIGHLIGHT_STYLES[comment]="fg=$comment"
    local style
    for style in alias suffix-alias global-alias function command \
        hashed-command builtin reserved-word; do
        ZSH_HIGHLIGHT_STYLES[$style]="fg=$command"
    done
    ZSH_HIGHLIGHT_STYLES[precommand]="fg=$command,italic"
    ZSH_HIGHLIGHT_STYLES[autodirectory]="fg=$option,italic"
    ZSH_HIGHLIGHT_STYLES[single-hyphen-option]="fg=$option"
    ZSH_HIGHLIGHT_STYLES[double-hyphen-option]="fg=$option"
    ZSH_HIGHLIGHT_STYLES[back-quoted-argument]="fg=$substitution"
    ZSH_HIGHLIGHT_STYLES[history-expansion]="fg=$substitution"
    for style in commandseparator back-quoted-argument-delimiter \
        back-double-quoted-argument back-dollar-quoted-argument; do
        ZSH_HIGHLIGHT_STYLES[$style]="fg=$separator"
    done
    ZSH_HIGHLIGHT_STYLES[path_pathseparator]="fg=$separator,underline"
    ZSH_HIGHLIGHT_STYLES[path_prefix_pathseparator]="fg=$separator,underline"
    for style in single-quoted-argument double-quoted-argument rc-quote \
        command-substitution-quoted command-substitution-delimiter-quoted; do
        ZSH_HIGHLIGHT_STYLES[$style]="fg=$string"
    done
    for style in single-quoted-argument-unclosed double-quoted-argument-unclosed \
        dollar-quoted-argument-unclosed back-quoted-argument-unclosed \
        unknown-token; do
        ZSH_HIGHLIGHT_STYLES[$style]="fg=$error"
    done
    ZSH_HIGHLIGHT_STYLES[path]="fg=$fg,underline"
    ZSH_HIGHLIGHT_STYLES[path_prefix]="fg=$fg,underline"
    for style in command-substitution-delimiter \
        command-substitution-delimiter-unquoted process-substitution-delimiter \
        dollar-quoted-argument dollar-double-quoted-argument assign named-fd \
        numeric-fd globbing redirection arg0 default cursor; do
        ZSH_HIGHLIGHT_STYLES[$style]="fg=$fg"
    done
}
ZSH_HIGHLIGHT_STYLES[cursor]='standout'

# Load Oh My Zsh
source "$ZSH/oh-my-zsh.sh"

# Starship prompt
export STARSHIP_CONFIG="$HOME/.config/starship.toml"
eval "$(starship init zsh)"

# zellij keeps the environment its session started with, so a shell in a
# session older than the running Hyprland names an instance that is gone,
# and `hyprctl reload` can't connect. Point it at the newest live one first.
hyprctl() {
    # The glob qualifiers below need zsh's own options, whoever calls this
    emulate -L zsh
    if [[ -n $XDG_RUNTIME_DIR && ! -d $XDG_RUNTIME_DIR/hypr/$HYPRLAND_INSTANCE_SIGNATURE ]]; then
        local live=($XDG_RUNTIME_DIR/hypr/*(N/om[1]))
        (( $#live )) && export HYPRLAND_INSTANCE_SIGNATURE=${live[1]:t}
    fi
    command hyprctl "$@"
}

# Enable history sharing across terminals
setopt SHARE_HISTORY
setopt HIST_IGNORE_ALL_DUPS
setopt HIST_FIND_NO_DUPS
# A leading space keeps a command out of the history, e.g. one with a token in it
setopt HIST_IGNORE_SPACE
# zsh rewrites the file from the in-memory list, so SAVEHIST above HISTSIZE
# would still cap the file at HISTSIZE.
HISTSIZE=100000
SAVEHIST=100000

# Editor: git and other tools exec this directly, bypassing oh-my-zsh's emacs
# alias, so plain "emacs" booted a second full Doom for every commit message.
# emacsclient reuses the daemon in the current terminal; -a '' starts one if
# none is running.
# Inside Emacs's own terminals (zellij panes included, which inherit
# INSIDE_EMACS), a terminal frame nested in the pane is awkward, so open a
# buffer in the Emacs frame instead; -r makes a frame if the daemon has none.
# C-x # finishes, e.g. a git commit or Claude Code's Ctrl-G prompt.
if [[ -n "$INSIDE_EMACS" ]]; then
    export EDITOR="emacsclient -r -a ''"
else
    export EDITOR="emacsclient -t -a ''"
fi
export VISUAL="$EDITOR"
export GIT_EDITOR="$EDITOR"

# Aliases
alias ll='ls -lah'
# pi on the local model (pi/local.sh)
alias pi-local='~/.config/pi/local.sh'

# extra_config for special variables for personnal or job configs
[ -f ~/.extra_config ] && source ~/.extra_config

# PATHs
# Unique entries only: every zellij pane is a nested shell that inherits PATH
# and would otherwise prepend each of these again.
typeset -U path PATH
export PATH="$HOME/.local/bin:$PATH"
export PATH="$HOME/.config/emacs/bin:$PATH"
export PATH="$HOME/.pi/agent/bin:$PATH"
export PATH="$HOME/.cargo/bin:$PATH"

# WSL2 (README, "WSL2"): wsl/wsl.conf leaves the Windows PATH out, since
# searching its /mnt/c directories made every command and prompt slow. The
# few Windows tools wanted are named here instead, by their full paths, and
# links open in Windows' browser through wslu's wslview.
if [[ -r /proc/sys/kernel/osrelease && "$(</proc/sys/kernel/osrelease)" == *[Mm]icrosoft* ]]; then
    explorer() { /mnt/c/Windows/explorer.exe "$@" }
    cmd() { /mnt/c/Windows/System32/cmd.exe "$@" }
    powershell() { /mnt/c/Windows/System32/WindowsPowerShell/v1.0/powershell.exe "$@" }
    wsl() { /mnt/c/Windows/System32/wsl.exe "$@" }
    clip() { /mnt/c/Windows/System32/clip.exe "$@" }
    export BROWSER=wslview
fi

# PyEnv
export PYENV_ROOT="$HOME/.pyenv"
export PATH="$PYENV_ROOT/bin:$PATH"
eval "$(pyenv init -)"

# Telemetry opt-outs
# Claude Code: usage metrics, error reports, surveys. NONESSENTIAL_TRAFFIC is
# deliberately not used because it also kills the autoupdater.
export DISABLE_TELEMETRY=1
export DISABLE_ERROR_REPORTING=1
export CLAUDE_CODE_DISABLE_FEEDBACK_SURVEY=1
# Superpowers visual companion fetches a version-tagged logo from primeradiant.com
export SUPERPOWERS_DISABLE_TELEMETRY=1
# RTK sends an anonymous daily ping
export RTK_TELEMETRY_DISABLED=1
# huggingface_hub (hf CLI)
export HF_HUB_DISABLE_TELEMETRY=1
# Catch-all convention honoured by many CLIs (consoledonottrack.com)
export DO_NOT_TRACK=1

# Zellij auto-start, written out rather than `zellij setup --generate-auto-start`:
# that one only checks $ZELLIJ, so an Emacs started from a zellij pane inherited
# it and every ghostel terminal silently got a plain shell.

if [[ -z "$ZELLIJ" ]]; then
    if [[ -n "$MY_ZELLIJ_SESSION" ]]; then
        # An Emacs project terminal: a named session that outlives Emacs, so a
        # crash only detaches it. Exit with zellij (detach, quit) to close the
        # buffer, but stay on an error so it can be read.
        # A session the zellij server lost (reboot, logout) is listed as EXITED,
        # and attaching resurrects it with its agent suspended behind an "ENTER
        # to run" prompt, outside any shell. Its processes are gone anyway, so
        # start afresh and let MY_ZELLIJ_RUN type the agent into zsh again.
        if zellij list-sessions --no-formatting 2>/dev/null \
                | awk -v s="$MY_ZELLIJ_SESSION" '$1 == s && /EXITED/ { found = 1 } END { exit !found }'; then
            zellij delete-session "$MY_ZELLIJ_SESSION"
        fi
        zellij attach --create "$MY_ZELLIJ_SESSION" && exit
    elif [[ "${INSIDE_EMACS%%,*}" != ghostel ]]; then
        # Plain ghostel terminals (M-x ghostel) skip this and stay plain zsh.
        # Every window joins one general session, so a crashed window's
        # shells are in the next one. Windows share it but not their view:
        # with mirror_session off, each can be on its own tab. Emacs's
        # projects get their own emacs-* sessions.
        zellij attach --create main
    fi
fi

# Inside a session Emacs created for its agent, the first pane runs
# MY_ZELLIJ_RUN as if typed: it lands in history, and quitting it leaves this
# shell. Reattaching to a live session spawns no shell, so it never runs twice,
# and unsetting it keeps the agent and later panes from inheriting it.
if [[ -n "$ZELLIJ" && -n "$MY_ZELLIJ_RUN" ]]; then
    if [[ "$ZELLIJ_PANE_ID" == 0 ]]; then
        typeset -g my_zellij_run="$MY_ZELLIJ_RUN"
        my_zellij_run_once() {
            add-zle-hook-widget -d line-init my_zellij_run_once
            BUFFER="$my_zellij_run"
            unset my_zellij_run
            zle accept-line
        }
        # The hook API, not zle-line-init itself, which plugins may own
        autoload -Uz add-zle-hook-widget
        add-zle-hook-widget line-init my_zellij_run_once
    fi
    unset MY_ZELLIJ_RUN
fi

# nvm resolving its default alias took ~1.2 s of a 1.6 s startup, paid by every
# zellij pane and Emacs terminal. --no-use loads only the nvm command; the
# newest installed Node goes on PATH directly, which is what the default alias
# `node` resolves to anyway. `nvm use` still switches per project.
export NVM_DIR="$HOME/.nvm"
[ -s "$NVM_DIR/nvm.sh" ] && \. "$NVM_DIR/nvm.sh" --no-use
[ -s "$NVM_DIR/bash_completion" ] && \. "$NVM_DIR/bash_completion"
my_node_bin=( "$NVM_DIR"/versions/node/*(N/nOn[1]) )
(( $#my_node_bin )) && export PATH="$my_node_bin[1]/bin:$PATH"
unset my_node_bin

#THIS MUST BE AT THE END OF THE FILE FOR SDKMAN TO WORK!!!
export SDKMAN_DIR="$HOME/.sdkman"
[[ -s "$HOME/.sdkman/bin/sdkman-init.sh" ]] && source "$HOME/.sdkman/bin/sdkman-init.sh"
