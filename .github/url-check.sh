# Shared URL rule for the compare and release jobs of build.yml.
#
# check_urls MODE VERSION FILE...
#   MODE is compare      (PRs, pushes, dispatches: nothing is published yet)
#             release-pre (before publishing: nothing public is touched)
#             release-post (after publishing: every URL must resolve)
#   VERSION is the BusyBox version (1.38.0), so the tag is v1.38.0.
#
# Every URL found in the files is classified once, here:
#   - blob/tree URLs on main are checked against the checked-out tree, never
#     over HTTP (files added in the same PR cannot resolve over HTTP yet);
#   - tag-specific URLs (vVERSION) and releases/latest/download/ URLs resolve
#     only once the release exists: compare checks them only when the release
#     already exists, as warnings; release-pre checks releases/download and
#     blob|tree URLs against the asset list and the checkout instead;
#     release-post fetches them;
#   - everything else is fetched; a failure on github.com is an error, a
#     failure anywhere else is a warning on every trigger, so no outside site
#     can block a release.
# Environment: ASSETS (release-pre: file listing the asset names about to be
# uploaded), GH_TOKEN (gh, for the compare job's "does the release exist").
check_urls() {
    mode="$1" version="$2"
    shift 2
    repo_path="$GITHUB_REPOSITORY"
    release_exists=0
    if [ "$mode" = compare ] && gh release view "v$version" -R "$GITHUB_REPOSITORY" >/dev/null 2>&1; then
        release_exists=1
    fi
    status=0
    warn=0
    fetch() {   # $1 = error|warn, $2 = url, $3 = ranged (for asset URLs)
        if [ "$3" = ranged ]; then range="-r 0-0"; else range=""; fi
        # release-post: a just-uploaded asset can 404 for a moment, so there a 404 is retried too.
        if [ "$mode" = release-post ] && [ "$3" = ranged ]; then retry_all=--retry-all-errors; else retry_all=""; fi
        # --retry otherwise covers transient failures only (timeouts, 5xx); a 404 is definitive and must not cost four attempts.
        if ! curl -fsSL --connect-timeout 15 --max-time 30 --retry 3 $retry_all --retry-delay 10 -o /dev/null $range "$2"; then
            case "$1" in error) echo "error: $2 does not resolve"; status=1 ;; *) echo "warning: $2 does not resolve"; warn=$((warn + 1)) ;; esac
        fi
    }
    in_tree() {   # $1 = url, $2 = ref (main or vVERSION)
        path="${1#*github.com/$repo_path/*/$2/}"
        path="${path%%[#?]*}"
        if [ -e "$path" ]; then echo "ok: $1 (in tree)"; else echo "error: $1: $path is not in the $2 checkout"; status=1; fi
    }
    for f in "$@"; do
        urls="$({ grep -E -o 'https?://[^[:space:]<>"`]+' "$f" || true; })"
        # A here-document, not a pipe: the loop must run in this shell so that
        # status and warn survive it.
        while IFS= read -r u; do
            [ -n "$u" ] || continue
            # Trailing sentence punctuation and link syntax are not part of a URL.
            while :; do
                case "$u" in *.|*,|*";"|*":"|*")"|*]|*"'") u="${u%?}" ;; *) break ;; esac
            done
            case "$u" in
                *"github.com/$repo_path/blob/main/"*|*"github.com/$repo_path/tree/main/"*) in_tree "$u" main ;;
                *releases/latest/download/*|*"/v$version/"*|*"/v$version")
                    case "$mode" in
                        compare) if [ "$release_exists" = 1 ]; then case "$u" in *releases/download/*|*releases/latest/download/*) fetch warn "$u" ranged ;; *) fetch warn "$u" ;; esac; else echo "deferred until published: $u"; fi ;;
                        release-pre)
                            case "$u" in
                                *"/releases/download/v$version/"*)
                                    name="${u##*/}"
                                    if grep -q -x -F "$name" "$ASSETS"; then echo "ok: $u (asset to be uploaded)"; else echo "error: $u: $name is not among the assets to upload"; status=1; fi ;;
                                *"github.com/$repo_path/blob/v$version/"*|*"github.com/$repo_path/tree/v$version/"*) in_tree "$u" "v$version" ;;
                                *) echo "deferred until published: $u" ;;
                            esac ;;
                        release-post)
                            case "$u" in *"/releases/download/v$version/"*|*releases/latest/download/*) fetch error "$u" ranged ;; *) fetch error "$u" ;; esac ;;
                    esac ;;
                *) case "$u" in *github.com/*) fetch error "$u" ;; *) fetch warn "$u" ;; esac ;;
            esac
        done <<EOF
$urls
EOF
        # Relative links ([text](path)) must resolve in the checkout.
        while IFS= read -r l; do
            [ -n "$l" ] || continue
            l="${l%%#*}"; l="${l%% *}"
            [ -e "$(dirname "$f")/$l" ] || { echo "error: $f: relative link $l is not in the checkout"; status=1; }
        done <<EOF
$(grep -E -o '\]\([^)]+\)' "$f" | sed -E 's/^\]\(//; s/\)$//' | grep -v -E '^(https?:|#)' || true)
EOF
    done
    echo "$warn URL warning(s)"
    return "$status"
}
