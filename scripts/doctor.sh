#!/bin/bash
# Reports drift between this repo and the deployed $HOME, without changing anything.
# With --fix, first asks what to do about each finding it knows how to handle, then reports.
# It decides from git, the links and the two lists below, never from a tool's name. It never
# commits, overwrites a file or deletes one.

REPO="$(cd "$(dirname "$0")/.." && pwd)"
MIXED="$REPO/scripts/mixed-config-dirs.txt"
LOCAL="$REPO/scripts/local-config.txt"
PRIVATE="$HOME/.config/dotfiles/local-config.txt"
problems=0
fixable=0

case "${1:-}" in
    "" | --fix) ;;
    *) echo "Usage: scripts/doctor.sh [--fix]" >&2; exit 2 ;;
esac

pass() { echo "✅ $1"; }
fail() {
    echo "❌ $1"
    printf '%s\n' "$2" | sed 's/^/   /'
    problems=$((problems + 1))
}

# is_local <path in ~/.config>: listed as reviewed and local.
is_local() {
    local glob
    while IFS= read -r glob; do
        # shellcheck disable=SC2053 # the glob is meant to match as a pattern
        [[ $1 == $glob ]] && return 0
    done < <(cat "$LOCAL" "$PRIVATE" 2>/dev/null | sed 's/#.*//; s/[[:space:]]*$//' | grep .)
    return 1
}

# A new tool's folder in ~/.config, or a new file in a mixed folder, is invisible to git status.
# Each must be a link into the repo or listed as reviewed and local. Prints the others.
unreviewed_entries() {
    local d entry
    cd "$HOME/.config" 2>/dev/null || return 0
    {
        find . -mindepth 1 -maxdepth 1 ! -type l
        while read -r d; do [ -d "$d" ] && find "./$d" -mindepth 1 -maxdepth 1 ! -type l; done < "$MIXED"
    } | sed 's|^\./||' | LC_ALL=C sort -u | while IFS= read -r entry; do
        grep -qxF -- "$entry" "$MIXED" || is_local "$entry" || printf '%s\n' "$entry"
    done
}

stow_drift() { stow -n -v -d "$REPO" -t "$HOME" home 2>&1 | grep -v 'in simulation mode'; }

# --- --fix ---

# ask <prompt> <allowed letters>: sets $answer. End of input means skip.
ask() {
    while true; do
        printf '   %s ' "$1"
        IFS= read -r answer || { echo; answer=s; return; }
        [ -n "$answer" ] && [ "${#answer}" -eq 1 ] && [[ $2 == *"$answer"* ]] && return
        echo "   Type one of these letters: $2"
    done
}

# What helps to tell configuration from app state.
describe() {
    # shellcheck disable=SC2012 # shown to a person, not parsed
    ls -ldh "$1" | sed 's/^/   /'
    case "$(ls -ld "$1")" in ?rw[x-]------*) echo "   Only you can read it, which often means private data." ;; esac
    if grep -rqIF -D skip -e "$HOME" -e "$(id -un)" "$1" 2>/dev/null; then
        echo "   ⚠️  It contains your home path or username."
    fi
}

view() {
    if [ -d "$1" ]; then ls -lA "$1"
    elif [ ! -f "$1" ]; then echo "Not a regular file."
    elif [ ! -s "$1" ]; then echo "Empty file."
    elif grep -qI . "$1"; then sed -n '1,80p' "$1"
    else echo "Binary file."
    fi | sed 's/^/   | /'
}

# choose <path> <prompt> <allowed letters>: ask, showing the file as often as wanted.
choose() {
    while true; do
        ask "$2" "$3"
        [ "$answer" = v ] || return
        view "$1"
    done
}

# Records a path in ~/.config as local, in the private list when its name reveals work.
list_local() {
    local glob
    glob="$(printf '%s' "$1" | sed 's/[][*?\\]/\\&/g')"
    ask "Does the name \"$1\" reveal work? The list it goes in is public otherwise. [y]es [n]o" yn
    if [ "$answer" = n ]; then
        grep -qxF '# Added by scripts/doctor.sh --fix.' "$LOCAL" || printf '\n# Added by scripts/doctor.sh --fix.\n' >> "$LOCAL"
        printf '%s\n' "$glob" >> "$LOCAL"
        echo "   Listed in scripts/local-config.txt"
    else
        mkdir -p "$(dirname "$PRIVATE")"
        printf '%s\n' "$glob" >> "$PRIVATE"
        echo "   Listed in $PRIVATE"
    fi
}

# move_out <path in ~/.config>: from the repo to the real ~/.config.
move_out() {
    local from="$REPO/home/.config/$1" to="$HOME/.config/$1"
    [ -L "$to" ] && [ "$to" -ef "$from" ] && rm "$to"
    if [ -e "$to" ] || [ -L "$to" ]; then
        echo "   Not moved: $to already exists. Compare the two and keep one."
        return 1
    fi
    mv "$from" "$to" && echo "   Moved to $to"
}

# Makes a folder in ~/.config real when it is one link into the repo, and moves out the files
# already listed as local. The restow afterwards links the tracked ones.
make_real() {
    local dir="$HOME/.config/$1" path
    if [ -L "$dir" ]; then
        [ "$dir" -ef "$REPO/home/.config/$1" ] || { echo "   Not changed: $dir links somewhere else."; return 1; }
        rm "$dir"
    fi
    mkdir -p "$dir" || return 1
    grep -qxF -- "$1" "$MIXED" || { echo "$1" >> "$MIXED"; LC_ALL=C sort -o "$MIXED" "$MIXED"; }
    while IFS= read -r -d '' path; do
        path="${path#home/.config/}"
        path="${path%/}"
        # A deeper one needs its own folder made real first.
        [ "$(dirname "$path")" = "$1" ] && is_local "$path" && move_out "$path"
    done < <(git -C "$REPO" ls-files -z --others --directory -- "home/.config/$1")
    return 0
}

keep_local() {
    local parent="" rest="$1"
    while [[ $rest == */* ]]; do
        parent="${parent:+$parent/}${rest%%/*}"
        rest="${rest#*/}"
        make_real "$parent" || return
    done
    # make_real already moved it when it was listed before.
    [ -e "$REPO/home/.config/$1" ] || return
    move_out "$1" && { is_local "$1" || list_local "$1"; }
}

restow() {
    local out
    out="$(stow -d "$REPO" -t "$HOME" home 2>&1)" || { echo "   Stow could not link everything:"; printf '%s\n' "$out" | sed 's/^/   /'; }
}

fix() {
    local path rel d entry drift strays=() keep=()

    if [ -L "$HOME/.config" ] || [ ! -d "$HOME/.config" ]; then
        echo "Nothing fixed: ~/.config must be a real directory first, see below."
        return
    fi

    while IFS= read -r -d '' path; do strays+=("${path%/}"); done \
        < <(git -C "$REPO" ls-files -z --others --directory -- home)
    # Ask about every file first: making a folder real affects all the files in it.
    for path in "${strays[@]}"; do
        rel="${path#home/.config/}"
        d="$(dirname "$rel")"
        # Moved below, when its folder is made real.
        [ -L "$HOME/.config/$d" ] && grep -qxF -- "$d" "$MIXED" && is_local "$rel" && continue
        echo ""
        echo "🔎 $path is in the repo folder, but git does not track it."
        if [ "$(basename "$path")" = .DS_Store ]; then
            echo "   Finder made it. Nothing needs it: rm \"$REPO/$path\""
            continue
        fi
        describe "$REPO/$path"
        if [ "$rel" = "$path" ]; then
            echo "   It is outside ~/.config, so this is yours to do: git add it if you want it in the"
            echo "   public repo, or move it out of $REPO/home if it belongs to this machine."
            continue
        fi
        echo "   A tool that writes to ~/.config/${rel%%/*} may have made it. If it is running, quit it first."
        if git -C "$REPO" check-ignore -q "$path"; then
            choose "$REPO/$path" "[l] keep on this machine only (suggested)  [v] view  [s] skip:" lvs
        else
            choose "$REPO/$path" "[l] keep on this machine only (suggested)  [t] track in the public repo  [v] view  [s] skip:" ltvs
        fi
        case "$answer" in
            l) keep+=("$rel") ;;
            t) git -C "$REPO" add -- "$path" && echo "   Staged, not committed." ;;
        esac
    done
    for rel in "${keep[@]}"; do
        echo ""
        echo "📦 ~/.config/$rel"
        keep_local "$rel"
    done
    [ "${#keep[@]}" -gt 0 ] && restow

    while IFS= read -r d <&3; do
        [ -d "$HOME/.config/$d" ] && [ ! -L "$HOME/.config/$d" ] && continue
        echo ""
        echo "🔎 ~/.config/$d is listed as a folder mixing configuration and app state, but is not a real folder here."
        echo "   Until it is, what the tool writes there can land in the repo. If the tool is running, quit it first."
        ask "[r] make it a real folder and link the tracked files (suggested)  [s] skip:" rs
        [ "$answer" = r ] && make_real "$d" && restow
    done 3< "$MIXED"

    drift="$(stow_drift)"
    if [ -n "$drift" ]; then
        echo ""
        if printf '%s\n' "$drift" | grep -qvE '^(LINK|MKDIR): '; then
            echo "🔎 Stow cannot link everything, and there is no safe automatic fix:"
            printf '%s\n' "$drift" | sed 's/^/   /'
            echo "   A plain file where a link should be usually means a tool saved by replacing the link."
            echo "   Compare it with the one in $REPO/home, copy over what you want to keep, move the"
            echo "   plain file away, then run this again."
        else
            echo "🔎 Files in the repo that are not linked yet:"
            printf '%s\n' "$drift" | sed 's/^/   /'
            ask "[r] run stow to link them (suggested)  [s] skip:" rs
            [ "$answer" = r ] && restow
        fi
    fi

    while IFS= read -r entry <&3; do
        # Tracked, so not local: a replaced link, or a real folder that is not listed as mixed.
        if [ -n "$(git -C "$REPO" ls-files -- "home/.config/$entry")" ]; then
            if [ -d "$HOME/.config/$entry" ]; then
                echo ""
                echo "🔎 ~/.config/$entry is a real folder, and the repo tracks files in it."
                echo "   If a tool also writes there, add \"$entry\" to scripts/mixed-config-dirs.txt and run this again."
            fi
            continue
        fi
        echo ""
        echo "🔎 ~/.config/$entry is new: not in the repo, and not listed as local."
        describe "$HOME/.config/$entry"
        choose "$HOME/.config/$entry" "[l] it stays on this machine only (suggested)  [v] view  [s] skip:" lvs
        [ "$answer" = l ] && list_local "$entry"
    done 3< <(unreviewed_entries)
}

if [ "${1:-}" = --fix ]; then
    fix
    echo ""
fi

# --- Report ---

echo "🩺 .dotfiles doctor ($REPO)"
echo ""

# Untracked or ignored files under home/ are app state that a tool wrote into the repo.
stray="$(git -C "$REPO" status --porcelain --ignored --untracked-files=all -- home | grep -E '^(\?\?|!!)')"
if [ -z "$stray" ]; then
    pass "No untracked or ignored files under home/"
else
    fail "Files under home/ that git does not track (app state written into the repo):" "$stray"
    fixable=1
fi

# An already-stowed package makes the dry run print only its simulation warning.
drift="$(stow_drift)"
if [ -z "$drift" ]; then
    pass "\$HOME matches the home package"
else
    fail "\$HOME differs from the home package (missing link, replaced file link, or conflict):" "$drift"
    fixable=1
fi

for dir in "$HOME/.config" "$HOME/.claude/skills" "$HOME/.agents/skills"; do
    if [ -L "$dir" ]; then
        fail "$dir is a link; it must be a real directory. Remove the link, mkdir it, then run scripts/setup.sh" "$(ls -l "$dir")"
    elif [ "$dir" = "$HOME/.config" ] && [ ! -d "$dir" ]; then
        fail "$dir is missing; it must be a real directory" "mkdir ~/.config, then restow"
    else
        pass "$dir is not a link"
    fi
done

while read -r d; do
    if [ -L "$HOME/.config/$d" ] || [ ! -d "$HOME/.config/$d" ]; then
        fail "$HOME/.config/$d must be a real directory; it mixes config and app state" "$(ls -ld "$HOME/.config/$d" 2>&1)"
        fixable=1
    else
        pass "$HOME/.config/$d is a real directory"
    fi
done < "$MIXED"

unreviewed="$(unreviewed_entries)"
if [ -z "$unreviewed" ]; then
    pass "Every entry in ~/.config is tracked or listed as local"
else
    fail "Not reviewed: track it (the ~/.config rules in AGENTS.md), or add it to scripts/local-config.txt, or to ~/.config/dotfiles/local-config.txt when its name reveals work:" "$(printf '%s\n' "$unreviewed" | sed "s|^|$HOME/.config/|")"
    fixable=1
fi

# Without a real ~/.gitconfig, git config --global writes into the repo through the link.
if [ -f "$HOME/.gitconfig" ] && [ ! -L "$HOME/.gitconfig" ]; then
    pass "$HOME/.gitconfig is a real file"
else
    fail "$HOME/.gitconfig must be a real file; it holds this machine's identities" \
        "cp $REPO/.gitconfig-template ~/.gitconfig, then fill it in: docs/git-identities.md"
fi

# env.zsh writes out what `brew shellenv` prints. A Homebrew update that prints other names or
# values must be copied into env.zsh.
brew_bin=""
for b in /opt/homebrew/bin/brew /usr/local/Homebrew/bin/brew; do [ -x "$b" ] && { brew_bin=$b; break; }; done
if [ -n "$brew_bin" ]; then
    names="$("$brew_bin" shellenv zsh | grep -oE '[A-Za-z_]+(\[1,0\])?=' | LC_ALL=C sort -u | tr '\n' ' ')"
    known='HOMEBREW_CELLAR= HOMEBREW_PREFIX= HOMEBREW_REPOSITORY= INFOPATH= MANPATH= PATH= fpath[1,0]= '
    # shellcheck disable=SC2016 # expanded by the shells below, not here
    show='printf "%s\n" "$HOMEBREW_PREFIX" "$HOMEBREW_CELLAR" "$HOMEBREW_REPOSITORY" "$INFOPATH"'
    want="$(env -i HOME="$HOME" PATH=/usr/bin:/bin /bin/bash -c "eval \"\$(\"$brew_bin\" shellenv bash)\"; $show")"
    got="$(env -i HOME="$HOME" PATH=/usr/bin:/bin zsh -c "$show" </dev/null 2>/dev/null)"
    if [ "$names" = "$known" ] && [ "$want" = "$got" ]; then
        pass "env.zsh matches brew shellenv"
    else
        fail "env.zsh differs from brew shellenv; update its Homebrew block" "brew shellenv sets: $names
env.zsh handles:     $known
brew shellenv values: ${want//$'\n'/ }
env.zsh values:       ${got//$'\n'/ }"
    fi
fi

broken="$({
    find "$HOME" -maxdepth 1 -type l -lname '*dotfiles*' ! -exec test -e {} \; -print
    find "$HOME/.config" -maxdepth 2 -type l -lname '*dotfiles*' ! -exec test -e {} \; -print
    find "$HOME/.claude/skills" "$HOME/.agents/skills" -maxdepth 1 -type l ! -exec test -e {} \; -print
} 2>/dev/null)"
if [ -z "$broken" ]; then
    pass "No broken links into the repo or the skill folders"
else
    fail "Links that point at nothing. Remove each one, or restore what it pointed at:" "$broken"
fi

if command -v mise >/dev/null && command -v jq >/dev/null; then
    if third_out="$("$REPO/scripts/install-skills.sh" --check 2>&1)"; then
        pass "Third-party skills match scripts/skill-sources.sh"
    else
        fail "Third-party skills differ from scripts/skill-sources.sh; run scripts/install-skills.sh:" "$third_out"
    fi
fi

if command -v gh >/dev/null; then
    if ext_out="$("$REPO/scripts/gh-extensions.sh" --check 2>&1)"; then
        pass "gh extensions match scripts/gh-extensions.sh"
    else
        fail "gh extensions differ from scripts/gh-extensions.sh; run it:" "$ext_out"
    fi
fi

if skills_out="$("$REPO/skills/dotfiles/new-skill/scripts/check-skills.sh" 2>&1)"; then
    pass "Skills in skills/dotfiles pass check-skills"
else
    fail "check-skills found problems:" "$skills_out"
fi

echo ""
if [ "$problems" -eq 0 ]; then
    echo "🎉 No problems found"
else
    echo "⚠️  $problems problem(s) found"
    [ "$fixable" -eq 1 ] && [ "${1:-}" != --fix ] && echo "   Run scripts/doctor.sh --fix to go through them one at a time."
    exit 1
fi
