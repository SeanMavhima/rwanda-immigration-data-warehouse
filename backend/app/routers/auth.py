from fastapi import APIRouter, Depends, Request
from pydantic import BaseModel, Field

from app.security.auth import Principal, authenticate, current_user
from common.config import get_settings

router = APIRouter(prefix="/auth", tags=["auth"])


class LoginRequest(BaseModel):
    username: str = Field(min_length=1, max_length=60)
    password: str = Field(min_length=1, max_length=200)
    otp: str = Field(default="", max_length=8, description="6-digit TOTP code")


@router.post("/login")
def login(body: LoginRequest, request: Request):
    token = authenticate(body.username, body.password, body.otp, request.client.host if request.client else None)
    return {"access_token": token, "token_type": "bearer", "expires_in": get_settings().jwt_ttl_minutes * 60}


@router.get("/me")
def me(user: Principal = Depends(current_user)):
    return {"username": user.username, "display_name": user.display_name, "roles": list(user.roles),
            "permissions": sorted(user.permissions), "db_role": user.db_role, "org_scope": list(user.org_scope)}
