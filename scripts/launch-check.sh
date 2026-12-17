#!/bin/bash
# Usage: scripts/launch-check.sh friends|beta|public   (read-only)
# Live checks plus the unticked boxes in docs/launch-gates.md. Exit 1 if not ready.
cd "$(dirname "$0")/.." || exit 2
case "$1" in friends) level=1;; beta) level=2;; public) level=3;; *) sed -n 2,3p "$0"; exit 2;; esac

ref=swjnmgfyvagkyugsndiv
fail=0
check() { # stage level, description, command...
  local need=$1 what=$2; shift 2
  [ "$need" -le "$level" ] || return 0
  if "$@" >/dev/null 2>&1; then echo "  ok    $what"; else echo "  TODO  $what"; fail=1; fi
}

key=$(grep -oE '"(eyJ|sb_publishable_)[^"]+"' VillageFeed/SupabaseConfig.swift | tr -d '"' | head -1)
auth=$(curl -s "https://$ref.supabase.co/auth/v1/settings" -H "apikey: $key")
secrets=$(supabase secrets list --project-ref $ref 2>/dev/null)
sql() { supabase db query --linked "$1" 2>/dev/null; }
cases=$(sql "select 'open_cases=' || count(*) as r from review_cases where not resolved")
hooks=$(sql "select 'hook=' || t.tgrelid::regclass::text as r from pg_trigger t join pg_proc p on p.oid = t.tgfoid where p.proname = 'http_request'")
has() { grep -q "$2" <<<"$1"; }

echo "Live checks:"
check 1 "Sign in with Apple enabled in Supabase" has "$auth" '"apple":true'
check 1 "Google sign-in enabled" has "$auth" '"google":true'
check 1 "AI reviewer key set" has "$secrets" '"ANTHROPIC_API_KEY"'
check 1 "No profiles or reports waiting on you (review_cases)" has "$cases" 'open_cases=0"'
for s in RESEND_API_KEY MODERATOR_EMAIL APNS_KEY_P8 APNS_KEY_ID APNS_TEAM_ID APNS_TOPIC APNS_ENV; do
  check 2 "Secret $s set" has "$secrets" "\"$s\""
done
for t in review_cases matches group_messages group_members profiles; do
  check 2 "Webhook on $t" has "$hooks" "hook=$t\""
done
check 3 "Email confirmation on" has "$auth" '"mailer_autoconfirm":false'

echo "Unticked in docs/launch-gates.md:"
todo=$(awk -v max="$level" '/^## /{n++} n>=1 && n<=max && /^- \[ \]/{print "  TODO  " substr($0, 7)}' docs/launch-gates.md)
[ -n "$todo" ] && { echo "$todo"; fail=1; }
[ $fail = 0 ] && echo "Ready for: $1" || echo "Not ready for: $1"
exit $fail
