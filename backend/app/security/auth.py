"""Authentication (password + TOTP MFA -> short-lived JWT) and authorisation dependencies."""
from __future__ import annotations

import uuid
from dataclasses import dataclass
from datetime import datetime, timedelta, timezone

import jwt
from fastapi import Depends, HTTPException, Request, status
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer

from app.db import audit, service_conn
from app.security.crypto import verify_password, verify_totp
from common.config import get_settings

MAX_FAILED = 5
LOCK_MINUTES = 15
# When a user holds several roles, the most capable database role is assumed.
DB_ROLE_PRECEDENCE = ["ridwip_analyst", "ridwip_steward", "ridwip_viewer", "ridwip_auditor"]

bearer = HTTPBearer(auto_error=False)


@dataclass(frozen=True)
class Principal:
    username: str
    display_name: str
    roles: tuple[str, ...]
    permissions: frozenset[str]
    db_role: str
    org_scope: tuple[str, ...]

    def can(self, permission: str) -> bool:
        return permission in self.permissions


def _load_user(username: str):
    with service_conn() as c:
        user = c.execute("SELECT * FROM app.user_account WHERE username = %s", (username,)).fetchone()
        if not user:
            return None, [], set(), None
        roles = c.execute("""SELECT r.role_code, r.db_role FROM app.user_role ur JOIN app.role r USING (role_code)
                             WHERE ur.user_id = %s ORDER BY r.role_code""", (user["user_id"],)).fetchall()
        perms = {r["permission"] for r in c.execute(
            """SELECT DISTINCT rp.permission FROM app.user_role ur JOIN app.role_permission rp USING (role_code)
               WHERE ur.user_id = %s""", (user["user_id"],)).fetchall()}
    db_roles = {r["db_role"] for r in roles}
    db_role = next((r for r in DB_ROLE_PRECEDENCE if r in db_roles), None)
    return user, [r["role_code"] for r in roles], perms, db_role


def authenticate(username: str, password: str, otp: str, client: str | None) -> str:
    """Returns a signed JWT or raises 401. Every outcome is audited."""
    s = get_settings()
    user, roles, perms, db_role = _load_user(username)
    now = datetime.now(timezone.utc)
    generic = HTTPException(status.HTTP_401_UNAUTHORIZED, "Invalid credentials or one-time code")
    if not user or not user["is_active"]:
        audit(username, None, "auth.login", "app.user_account", "failure", {"reason": "unknown_or_inactive"}, client)
        raise generic
    if user["locked_until"] and user["locked_until"] > now:
        audit(username, None, "auth.login", "app.user_account", "failure", {"reason": "locked"}, client)
        raise HTTPException(status.HTTP_423_LOCKED, "Account temporarily locked")
    ok = verify_password(password, user["password_hash"])
    if ok and user["mfa_enabled"]:
        ok = bool(user["mfa_secret"]) and verify_totp(user["mfa_secret"], otp)
    with service_conn() as c:
        if not ok:
            failed = user["failed_attempts"] + 1
            c.execute("""UPDATE app.user_account SET failed_attempts = %s,
                         locked_until = CASE WHEN %s >= %s THEN now() + make_interval(mins => %s) END
                         WHERE user_id = %s""", (failed, failed, MAX_FAILED, LOCK_MINUTES, user["user_id"]))
        else:
            c.execute("UPDATE app.user_account SET failed_attempts = 0, locked_until = NULL, last_login_at = now() "
                      "WHERE user_id = %s", (user["user_id"],))
    if not ok:
        audit(username, None, "auth.login", "app.user_account", "failure", {"reason": "bad_password_or_otp"}, client)
        raise generic
    if not db_role:
        audit(username, None, "auth.login", "app.user_account", "failure", {"reason": "no_role"}, client)
        raise HTTPException(status.HTTP_403_FORBIDDEN, "No role assigned")
    claims = {"sub": username, "name": user["display_name"], "roles": roles, "perms": sorted(perms),
              "dbr": db_role, "scope": list(user["org_scope"]), "jti": str(uuid.uuid4()),
              "iat": int(now.timestamp()), "exp": int((now + timedelta(minutes=s.jwt_ttl_minutes)).timestamp()),
              "iss": "ridwip-prototype"}
    audit(username, ",".join(roles), "auth.login", "app.user_account", "success", {"jti": claims["jti"]}, client)
    return jwt.encode(claims, s.jwt_secret, algorithm="HS256")


def current_user(request: Request, creds: HTTPAuthorizationCredentials | None = Depends(bearer)) -> Principal:
    if creds is None:
        raise HTTPException(status.HTTP_401_UNAUTHORIZED, "Authentication required")
    try:
        claims = jwt.decode(creds.credentials, get_settings().jwt_secret, algorithms=["HS256"],
                            issuer="ridwip-prototype", options={"require": ["exp", "sub", "iss"]})
    except jwt.PyJWTError:
        raise HTTPException(status.HTTP_401_UNAUTHORIZED, "Invalid or expired token")
    p = Principal(claims["sub"], claims.get("name", claims["sub"]), tuple(claims["roles"]),
                  frozenset(claims["perms"]), claims["dbr"], tuple(claims["scope"]))
    request.state.principal = p
    return p


def require(permission: str):
    def _dep(user: Principal = Depends(current_user)) -> Principal:
        if not user.can(permission):
            audit(user.username, ",".join(user.roles), "authz.denied", permission, "failure")
            raise HTTPException(status.HTTP_403_FORBIDDEN, f"Missing permission: {permission}")
        return user
    return _dep
