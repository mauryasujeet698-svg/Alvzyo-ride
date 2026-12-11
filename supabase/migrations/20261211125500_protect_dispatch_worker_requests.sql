-- Scheduled HTTP request headers contain a scoped worker credential.
revoke select on net.http_request_queue from public, anon, authenticated;

-- Replace the credential after restricting visibility of queued requests.
update dispatch_private.worker
set token = replacement.token,
    hash = encode(extensions.digest(replacement.token, 'sha256'), 'hex')
from (
  select replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', '') as token
) as replacement;
