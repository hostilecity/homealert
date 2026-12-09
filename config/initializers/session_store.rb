# Keep people signed in for as long as browsers allow. Without an expiry the
# session cookie is a browser-session cookie, and an iOS Home Screen app drops
# those whenever iOS closes it, so the phone was signed out after nearly every
# restart.
#
# 400 days is the most Chrome will keep a cookie (Safari keeps server-set
# cookies at least as long). Because an expiry is set, Rack re-sends the cookie
# on every request, so the 400 days run from the last visit, not from sign-in.
#
# The allowlist is still checked on every request (ApplicationController), so
# removing someone from ALLOWED_EMAILS signs them out immediately.
#
# The key is the name Rails already used, so deploying this keeps everyone's
# current sign-in (without it, session_store renames the cookie to _session_id).
Rails.application.config.session_store :cookie_store, key: "_homealert_session", expire_after: 400.days
