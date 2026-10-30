# gate-verdict.sh -- the words every gate judges with (docs/conventions.md section 2: gates).
#
# Sourced, not executed:
#     source "$SCRIPT_DIR/../lib/gate-verdict.sh"
#     GATE_LABEL="section map"       # what this gate is called, once
#     fail() { gate_fail "$*"; }     # keep local call sites reading `fail "..."`
#     ...
#     gate_verdict "3 sections, 41 arms"
#
# Three words, one shape, so a gate's output can be read without knowing which gate it was:
#   OK    the tree satisfied the invariant; the parenthetical is the count that proves it ran
#   FAIL  the invariant was violated; written to stderr with the label and the reason
#   exit  exit status 1 when anything failed, 0 when nothing did (usage errors stay 2, raised by the
#         gate itself, because "could not run" is not a verdict about the tree)
#
# What stays local is the *label* and every message: a gate's diagnosis is the part worth writing
# description by description, while the words around it are the part worth not repeating twenty
# times. A gate that accumulates several problems calls gate_fail repeatedly and ends in
# gate_verdict; a gate that stops at the first one calls gate_fail and then gate_verdict, which
# reports the exit status either way.

GATE_LABEL="${GATE_LABEL:-gate}"
GATE_BAD=0

# gate_fail <reason...>
gate_fail() {
    printf '%s: FAIL -- %s\n' "$GATE_LABEL" "$*" >&2
    GATE_BAD=1
}

# gate_ok [detail]
gate_ok() {
    if [ "$#" -gt 0 ]; then
        printf '%s: OK (%s)\n' "$GATE_LABEL" "$*"
    else
        printf '%s: OK\n' "$GATE_LABEL"
    fi
}

# gate_verdict [detail]
#
# The last line a gate runs. Prints the OK line with its evidence count, or exits 1 after the FAIL
# lines already written.
gate_verdict() {
    [ "$GATE_BAD" -eq 0 ] || exit 1
    gate_ok "$@"
    exit 0
}
