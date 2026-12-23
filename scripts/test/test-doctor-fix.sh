#!/bin/bash
# Runs doctor.sh --fix against a throwaway repo and HOME, with made-up tools. Each case pipes in the
# answers a person would type. The cases share nothing, so they run at the same time.
set -uo pipefail

DOCTOR="$(cd "$(dirname "$0")/.." && pwd)/doctor.sh"
ROOT="$(mktemp -d)" || exit 1
trap 'rm -rf "$ROOT"' EXIT

ok() { if eval "$2"; then echo "PASS  $name: $1"; else echo "FAIL  $name: $1"; fi; }

# new_case <name>: a repo tracking alpha, beta/sub and omega, all deployed as folder links.
new_case() {
    name="$1"
    R="$ROOT/$1/repo" H="$ROOT/$1/home"
    C="$R/home/.config"
    mkdir -p "$H/.config" "$C/alpha" "$C/beta/sub" "$C/omega" "$R/home/.zsh" "$R/scripts" "$R/skills/dotfiles/new-skill/scripts"
    cp "$DOCTOR" "$R/scripts/"
    for stub in scripts/install-skills.sh scripts/gh-extensions.sh skills/dotfiles/new-skill/scripts/check-skills.sh; do
        printf '#!/bin/bash\n' > "$R/$stub"
        chmod +x "$R/$stub"
    done
    : > "$R/scripts/mixed-config-dirs.txt"
    echo "dotfiles" > "$R/scripts/local-config.txt"
    for f in alpha/keys beta/main beta/sub/theme omega/keys; do echo tracked > "$C/$f"; done
    echo tracked > "$R/home/.zsh/env"
    git -C "$R" init -q
    git -C "$R" add .
    git -C "$R" -c user.name=t -c user.email=t@example.com -c commit.gpgsign=false -c core.hooksPath=/dev/null commit -qm start
    stow -d "$R" -t "$H" home
}

# doctor <answers> [args]: one letter per question.
doctor() {
    local answers="$1"
    shift
    out="$(printf '%s' "$answers" | sed 's/./&\
/g' | HOME="$H" /bin/bash "$R/scripts/doctor.sh" "$@" 2>&1)"
}
asked() { grep -cE '^   .*(\[s\] skip:|\[y\]es \[n\]o) ' <<< "$out"; }
clean() { [ -z "$(git -C "$R" ls-files --others --directory -- home)" ]; }

case_keep_local() {
    new_case keep-local
    echo "path: $H" > "$H/.config/alpha/state"; chmod 600 "$H/.config/alpha/state"
    mkdir "$H/.config/alpha/empty"
    doctor ""
    ok "the report points to --fix" 'grep -q "doctor.sh --fix" <<< "$out"'
    ok "the report changes nothing" '[ -L "$H/.config/alpha" ] && [ -f "$C/alpha/state" ]'
    doctor "lvlnn" --fix
    ok "warns about the home path" 'grep -q "contains your home path" <<< "$out"'
    ok "the folder is real" '[ -d "$H/.config/alpha" ] && [ ! -L "$H/.config/alpha" ]'
    ok "the file moved with its contents and permissions" '[ "$(cat "$H/.config/alpha/state")" = "path: $H" ] && [[ "$(ls -l "$H/.config/alpha/state")" == -rw-------* ]]'
    ok "the empty folder moved" '[ -d "$H/.config/alpha/empty" ] && [ ! -L "$H/.config/alpha/empty" ]'
    ok "the tracked file is a link" '[ -L "$H/.config/alpha/keys" ] && [ "$(cat "$H/.config/alpha/keys")" = tracked ]'
    ok "nothing is left in the repo folder" clean
    ok "both lists are updated" 'grep -qx alpha "$R/scripts/mixed-config-dirs.txt" && grep -qx alpha/state "$R/scripts/local-config.txt" && grep -qx alpha/empty "$R/scripts/local-config.txt"'
    ok "other folders stay linked" '[ -L "$H/.config/omega" ]'
    ok "nothing is committed" '[ "$(git -C "$R" rev-list --count HEAD)" = 1 ]'
    doctor "" --fix
    ok "a second run asks nothing" '[ "$(asked)" = 0 ]'
    echo new > "$H/.config/alpha/other"
    doctor "ln" --fix
    ok "a different new file is asked about" 'grep -qx alpha/other "$R/scripts/local-config.txt"'
}

case_nested() {
    new_case nested
    echo x > "$H/.config/beta/sub/a [1] file"
    doctor "ln" --fix
    ok "the nested file moved" '[ -f "$H/.config/beta/sub/a [1] file" ] && clean'
    ok "both levels are real and listed" '[ ! -L "$H/.config/beta" ] && [ ! -L "$H/.config/beta/sub" ] && [ "$(tr "\n" " " < "$R/scripts/mixed-config-dirs.txt")" = "beta beta/sub " ]'
    ok "tracked files at both levels are links" '[ -L "$H/.config/beta/main" ] && [ -L "$H/.config/beta/sub/theme" ]'
    doctor "" --fix
    ok "a second run asks nothing" '[ "$(asked)" = 0 ]'
}

case_track_and_skip() {
    new_case track-and-skip
    echo x > "$H/.config/alpha/a-track"; echo x > "$H/.config/alpha/b-skip"
    doctor "ts" --fix
    ok "the tracked one is staged only" '[ "$(git -C "$R" diff --cached --name-only)" = home/.config/alpha/a-track ]'
    ok "the skipped one is untouched" '[ -f "$C/alpha/b-skip" ] && [ -L "$H/.config/alpha" ]'
}

case_private_name() {
    new_case private-name
    echo x > "$H/.config/alpha/secret-name"; mkdir "$H/.config/newtool"
    doctor "lyly" --fix
    ok "names go in the private list only" 'grep -qx alpha/secret-name "$H/.config/dotfiles/local-config.txt" && grep -qx newtool "$H/.config/dotfiles/local-config.txt" && ! grep -qE "secret-name|newtool" "$R/scripts/local-config.txt"'
}

case_other_machine() {
    new_case other-machine
    echo mine > "$H/.config/omega/state"
    echo omega >> "$R/scripts/mixed-config-dirs.txt"; echo omega/state >> "$R/scripts/local-config.txt"
    doctor "r" --fix
    ok "one question converts the folder" '[ "$(asked)" = 1 ] && [ ! -L "$H/.config/omega" ] && [ -L "$H/.config/omega/keys" ]'
    ok "its local file moved" '[ "$(cat "$H/.config/omega/state")" = mine ] && [ ! -L "$H/.config/omega/state" ] && clean'
}

case_not_linked() {
    new_case not-linked
    mkdir "$C/gamma"; echo tracked > "$C/gamma/conf"; git -C "$R" add home
    doctor "r" --fix
    ok "stow links it" '[ "$(cat "$H/.config/gamma/conf")" = tracked ] && [ -L "$H/.config/gamma" ]'
}

case_replaced_link() {
    new_case replaced-link
    echo alpha > "$R/scripts/mixed-config-dirs.txt"
    rm "$H/.config/alpha"; mkdir "$H/.config/alpha"; echo saved > "$H/.config/alpha/keys"
    doctor "" --fix
    ok "it explains and changes nothing" '[ "$(asked)" = 0 ] && grep -q "no safe automatic fix" <<< "$out" && [ "$(cat "$H/.config/alpha/keys")" = saved ] && [ "$(cat "$C/alpha/keys")" = tracked ]'
}

case_never_overwrites() {
    new_case never-overwrites
    rm "$H/.config/alpha"; mkdir "$H/.config/alpha"; echo home > "$H/.config/alpha/state"; echo repo > "$C/alpha/state"
    echo alpha > "$R/scripts/mixed-config-dirs.txt"
    doctor "l" --fix
    ok "both files survive" '[ "$(cat "$H/.config/alpha/state")" = home ] && [ "$(cat "$C/alpha/state")" = repo ]'
}

case_outside_config() {
    new_case outside-config
    echo x > "$H/.zsh/cache"; touch "$C/alpha/.DS_Store"
    doctor "" --fix
    ok "it explains and changes nothing" '[ "$(asked)" = 0 ] && grep -q "outside ~/.config" <<< "$out" && [ -f "$R/home/.zsh/cache" ] && [ -f "$C/alpha/.DS_Store" ] && [ -L "$H/.config/alpha" ]'
}

case_no_answers() {
    new_case no-answers
    echo x > "$H/.config/alpha/state"; mkdir "$H/.config/newtool"
    before="$(git -C "$R" status --porcelain)"
    doctor "" --fix
    ok "end of input changes nothing" '[ "$(git -C "$R" status --porcelain)" = "$before" ] && [ -L "$H/.config/alpha" ]'
}

cases="$(compgen -A function case_)"
for c in $cases; do
    { "$c"; echo "DONE"; } > "$ROOT/$c.log" 2>&1 &
done
wait
for c in $cases; do
    grep -v '^DONE$' "$ROOT/$c.log"
    # A case that stopped early must not count as passed.
    [ "$(tail -1 "$ROOT/$c.log")" = DONE ] || echo "FAIL  $c did not finish"
done | tee "$ROOT/all.log"

echo ""
if grep -q '^FAIL' "$ROOT/all.log" || ! grep -q '^PASS' "$ROOT/all.log"; then
    echo "Some doctor --fix tests failed"
    exit 1
fi
echo "All doctor --fix tests passed"
