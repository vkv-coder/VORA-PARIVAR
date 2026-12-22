-- vp_members/vp_otp_codes/vp_sessions/vp_login_attempts were created with the
-- default Postgres GRANT ALL to anon/authenticated still in place (the init
-- migration's own comment says "anon has zero direct table access" but never
-- actually revoked the default grant). RLS is enabled with zero policies on
-- all four, so this is currently inert, but it's a landmine: any future
-- permissive policy on any of these tables would instantly expose session
-- tokens, OTP codes, and member PII to direct anon/authenticated access.
-- All real access goes through the vp_* SECURITY DEFINER RPCs, which run as
-- the function owner and are unaffected by this revoke.

revoke all on public.vp_members from anon, authenticated;
revoke all on public.vp_otp_codes from anon, authenticated;
revoke all on public.vp_sessions from anon, authenticated;
revoke all on public.vp_login_attempts from anon, authenticated;
