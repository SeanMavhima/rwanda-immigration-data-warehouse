"""User and role management (application RBAC + organisational scope)."""
from __future__ import annotations

from fastapi import APIRouter, Depends, HTTPException
from pydantic import BaseModel, Field

from app.db import audit, scoped_conn, service_conn
from app.security.auth import Principal, require
from app.security.crypto import hash_password, new_totp_secret

router = APIRouter(prefix="/admin", tags=["admin"])


class NewUser(BaseModel):
    username: str = Field(pattern=r"^[a-z][a-z0-9_.]{2,59}$")
    display_name: str = Field(min_length=2, max_length=120)
    password: str = Field(min_length=12, max_length=200)
    roles: list[str] = Field(min_length=1)
    org_scope: list[str] = Field(default_factory=lambda: ["ALL"])


class UserPatch(BaseModel):
    roles: list[str] | None = None
    org_scope: list[str] | None = None
    is_active: bool | None = None


@router.get("/roles")
def roles(user: Principal = Depends(require("users:manage"))):
    with service_conn() as c:
        return c.execute("""SELECT r.role_code, r.role_name, r.description, r.db_role,
                                   array_agg(p.permission ORDER BY p.permission) AS permissions
                            FROM app.role r LEFT JOIN app.role_permission p USING (role_code)
                            GROUP BY 1, 2, 3, 4 ORDER BY 1""").fetchall()


def _list_users(c):
    return c.execute("""SELECT u.user_id, u.username, u.display_name, u.mfa_enabled, u.org_scope, u.is_active,
                               u.failed_attempts, u.locked_until, u.last_login_at, u.access_review_due,
                               coalesce(array_agg(ur.role_code ORDER BY ur.role_code) FILTER (WHERE ur.role_code IS NOT NULL), '{}') AS roles
                        FROM app.user_account u LEFT JOIN app.user_role ur USING (user_id)
                        GROUP BY u.user_id ORDER BY u.username""").fetchall()


@router.get("/users")
def users(user: Principal = Depends(require("users:manage"))):
    with service_conn() as c:
        return _list_users(c)


@router.get("/users/review")
def access_review(user: Principal = Depends(require("users:view"))):
    """Read-only access review for auditors (no secrets)."""
    with scoped_conn("ridwip_auditor", list(user.org_scope)) as c:
        return _list_users(c)


@router.post("/users", status_code=201)
def create_user(body: NewUser, user: Principal = Depends(require("users:manage"))):
    secret = new_totp_secret()
    with service_conn() as c:
        valid = {r["role_code"] for r in c.execute("SELECT role_code FROM app.role").fetchall()}
        if not set(body.roles) <= valid:
            raise HTTPException(400, f"unknown roles: {sorted(set(body.roles) - valid)}")
        if c.execute("SELECT 1 FROM app.user_account WHERE username = %s", (body.username,)).fetchone():
            raise HTTPException(409, "username already exists")
        uid = c.execute("""INSERT INTO app.user_account (username, display_name, password_hash, mfa_secret, org_scope)
                           VALUES (%s,%s,%s,%s,%s) RETURNING user_id""",
                        (body.username, body.display_name, hash_password(body.password), secret, body.org_scope)).fetchone()["user_id"]
        for r in body.roles:
            c.execute("INSERT INTO app.user_role (user_id, role_code, granted_by) VALUES (%s,%s,%s)", (uid, r, user.username))
    audit(user.username, ",".join(user.roles), "user.create", f"user:{body.username}",
          detail={"roles": body.roles, "scope": body.org_scope})
    # The TOTP secret is shown ONCE for enrolment in an authenticator app.
    return {"user_id": uid, "username": body.username,
            "totp_provisioning_uri": f"otpauth://totp/RIDWIP:{body.username}?secret={secret}&issuer=RIDWIP-Prototype"}


@router.patch("/users/{user_id}")
def update_user(user_id: int, body: UserPatch, user: Principal = Depends(require("users:manage"))):
    with service_conn() as c:
        target = c.execute("SELECT username FROM app.user_account WHERE user_id = %s", (user_id,)).fetchone()
        if not target:
            raise HTTPException(404, "user not found")
        if target["username"] == user.username and body.is_active is False:
            raise HTTPException(400, "you cannot deactivate yourself")
        if body.org_scope is not None:
            c.execute("UPDATE app.user_account SET org_scope = %s WHERE user_id = %s", (body.org_scope, user_id))
        if body.is_active is not None:
            c.execute("UPDATE app.user_account SET is_active = %s WHERE user_id = %s", (body.is_active, user_id))
        if body.roles is not None:
            c.execute("DELETE FROM app.user_role WHERE user_id = %s", (user_id,))
            for r in body.roles:
                c.execute("INSERT INTO app.user_role (user_id, role_code, granted_by) VALUES (%s,%s,%s)",
                          (user_id, r, user.username))
    audit(user.username, ",".join(user.roles), "user.update", f"user:{target['username']}",
          detail=body.model_dump(exclude_none=True))
    return {"updated": True}
