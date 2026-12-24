#!/usr/bin/env bash
# fetch-github.sh — henter GitHub-data for en valgt org og skriver samlet JSON til stdout.
# Deles av SwiftBar- og Übersicht-widgetene.
set -uo pipefail

# PATH-gotcha: SwiftBar/Übersicht kjører med minimal PATH. Sørg for at gh og jq finnes.
export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:$PATH"

# Konfig: ekte verdi i config.sh (gitignorert), placeholder i config.example.sh.
# Hoppes over i fixture-modus så tester er deterministiske (ORG settes da av testen).
SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
if [[ -z "${GH_FIXTURE_DIR:-}" ]]; then
  if [[ -f "$SELF_DIR/config.sh" ]]; then
    # shellcheck disable=SC1091
    source "$SELF_DIR/config.sh"
  elif [[ -f "$SELF_DIR/config.example.sh" ]]; then
    # shellcheck disable=SC1091
    source "$SELF_DIR/config.example.sh"
  fi
fi
ORG="${ORG:-your-github-org}"
LIMIT=30

# Test-seam: les fra fixtures hvis GH_FIXTURE_DIR er satt, ellers kall gh.
_fetch() { # $1=fixture-navn, resten=ekte kommando
  local name="$1"; shift
  if [[ -n "${GH_FIXTURE_DIR:-}" ]]; then
    cat "$GH_FIXTURE_DIR/$name.json"
  else
    "$@"
  fi
}

emit_error() { # $1=melding
  jq -n --arg err "$1" --arg local "$(date +%H:%M)" \
    '{ok:false, error:$err, updatedAt:null, updatedAtLocal:$local,
      notifications:[], reviewRequested:[], myPullRequests:[], assignedIssues:[]}'
}

# Sjekk gh kun i ekte modus
if [[ -z "${GH_FIXTURE_DIR:-}" ]]; then
  command -v gh >/dev/null 2>&1 || { emit_error "gh CLI er ikke installert"; exit 0; }
  gh auth status >/dev/null 2>&1 || { emit_error "Ikke innlogget i gh (kjør: gh auth login)"; exit 0; }
fi

# Hent rådata. Feiler ett kall, melder vi feil: et tomt svar ville sett ut som «alt er rolig».
hent() { # $1=navn i feilmeldingen, resten=argumenter til _fetch
  local navn="$1" svar; shift
  if ! svar="$(_fetch "$@" 2>/dev/null)" || ! jq -e 'type == "array"' >/dev/null 2>&1 <<<"$svar"; then
    emit_error "Fikk ikke hentet $navn fra GitHub (sjekk nettet, eller kjør: gh api rate_limit)"
    return 1
  fi
  printf '%s' "$svar"
}

# Ved feil er det feilmeldingen fra hent() som ligger i variabelen
notifications_raw="$(hent "varsler" notifications gh api notifications)" || { echo "$notifications_raw"; exit 0; }
review_raw="$(hent "reviews" review gh search prs --review-requested=@me --state=open --owner="$ORG" --limit "$LIMIT" --json number,title,url,repository)" || { echo "$review_raw"; exit 0; }
mine_raw="$(hent "PR-er" mine gh search prs --author=@me --state=open --owner="$ORG" --limit "$LIMIT" --json number,title,url,repository)" || { echo "$mine_raw"; exit 0; }
issues_raw="$(hent "issues" issues gh search issues --assignee=@me --state=open --owner="$ORG" --limit "$LIMIT" --json number,title,url,repository,isPullRequest)" || { echo "$issues_raw"; exit 0; }

UPDATED_AT="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
UPDATED_LOCAL="$(date +%H:%M)"

jq -n \
  --arg updatedAt "$UPDATED_AT" \
  --arg updatedAtLocal "$UPDATED_LOCAL" \
  --arg org "$ORG" \
  --argjson notifications "$notifications_raw" \
  --argjson review "$review_raw" \
  --argjson mine "$mine_raw" \
  --argjson issues "$issues_raw" \
  '
  def toBrowserUrl:
    gsub("api\\.github\\.com/repos/"; "github.com/") | gsub("/pulls/"; "/pull/");
  {
    ok: true,
    error: null,
    updatedAt: $updatedAt,
    updatedAtLocal: $updatedAtLocal,
    notifications: ($notifications
      | map(select(.repository.owner.login == $org))
      | map({title: .subject.title, repo: .repository.full_name, reason: .reason,
             url: ((.subject.url // "") | toBrowserUrl)})),
    reviewRequested: ($review  | map({number, title, repo: .repository.nameWithOwner, url})),
    myPullRequests:  ($mine    | map({number, title, repo: .repository.nameWithOwner, url})),
    assignedIssues:  ($issues  | map(select(.isPullRequest == false))
                               | map({number, title, repo: .repository.nameWithOwner, url}))
  }
  '
