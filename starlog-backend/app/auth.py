from fastapi import Header, HTTPException, Depends
import httpx
from .config import settings
from .db import supabase

ROLE_ENV = {
    "super_admin": settings.starlog_admin,
    "graphics_admin": settings.admin_design,
    "web_admin": settings.admin_web,
    "video_admin": settings.admin_video,
    "email_admin": settings.admin_email,
}


def _emails(value: str) -> set[str]:
    return {x.strip().lower() for x in (value or "").split(",") if x.strip()}


def configured_role_for_email(email: str | None):
    normalized = (email or "").strip().lower()
    if not normalized:
        return None
    # Super Admin wins if an address is accidentally configured in multiple roles.
    for role in ("super_admin", "graphics_admin", "web_admin", "video_admin", "email_admin"):
        if normalized in _emails(ROLE_ENV.get(role, "")):
            return role
    # Backward compatibility with the previous environment variable.
    if normalized in _emails(settings.admin_emails):
        return "super_admin"
    return None


async def current_user(authorization: str | None = Header(default=None)):
    if not authorization or not authorization.lower().startswith("bearer "):
        raise HTTPException(401, "Missing bearer token")
    token = authorization.split(" ", 1)[1].strip()
    try:
        async with httpx.AsyncClient(timeout=10) as client:
            r = await client.get(
                f"{settings.supabase_url}/auth/v1/user",
                headers={"Authorization": f"Bearer {token}", "apikey": settings.supabase_service_role_key},
            )
        if r.status_code != 200:
            raise HTTPException(401, "Invalid or expired token")
        return r.json()
    except httpx.HTTPError:
        raise HTTPException(503, "Authentication service unavailable")


async def require_admin(user=Depends(current_user)):
    uid = user.get("id")
    email = (user.get("email") or "").strip().lower()
    row = supabase.table("admins").select("user_id,role,username,email,is_disabled").eq("user_id", uid).limit(1).execute()
    if row.data and row.data[0].get("is_disabled"):
        raise HTTPException(403, "Administrator account is disabled")

    env_role = configured_role_for_email(email)
    if not env_role:
        # Database rows alone never grant authority: the current backend allowlist
        # must still authorize the exact Supabase Auth email on every request.
        raise HTTPException(403, "Admin access required: email is not in an administrator environment allowlist")

    username = email.split("@", 1)[0][:80]
    supabase.table("admins").upsert({
        "user_id": uid,
        "username": username,
        "email": email,
        "role": env_role,
    }, on_conflict="user_id").execute()
    return user


def require_role(*allowed_roles: str):
    async def _guard(user=Depends(require_admin)):
        rows = supabase.table("admins").select("role,is_disabled").eq("user_id", user["id"]).limit(1).execute().data or []
        if not rows or rows[0].get("is_disabled"):
            raise HTTPException(403, "Administrator account is disabled or not provisioned")
        role = rows[0].get("role")
        if role != "super_admin" and role not in allowed_roles:
            raise HTTPException(403, "Your administrator role cannot access this request")
        return user
    return _guard
