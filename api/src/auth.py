import base64
import hashlib
import html as html_lib
import json
import secrets
from typing import Any
from datetime import datetime, timedelta, timezone
from urllib.parse import urlencode, urlsplit, urlunsplit
import httpx
from fastapi import APIRouter, Depends, HTTPException, Cookie, Response, Request
from fastapi.responses import HTMLResponse, RedirectResponse
from pydantic import BaseModel, Field
from sqlalchemy.ext.asyncio import AsyncSession
from sqlalchemy import select, delete, func
from .database import get_db
from .models import User, Session, UserPreference
from .config import settings
from .auth_local import hash_password, verify_password, local_uid, LOCAL_UID_PREFIX

router = APIRouter(prefix="/auth", tags=["auth"])

SESSION_TTL_DAYS = 30

# OIDC discovery document, fetched once from
# {oidc_issuer}/.well-known/openid-configuration and cached for the process.
_oidc_meta: dict | None = None


async def _oidc_metadata() -> dict:
    global _oidc_meta
    if _oidc_meta is None:
        issuer = settings.oidc_issuer.rstrip("/")
        async with httpx.AsyncClient(timeout=10) as client:
            resp = await client.get(f"{issuer}/.well-known/openid-configuration")
            resp.raise_for_status()
            _oidc_meta = resp.json()
    return _oidc_meta


def _decode_jwt_claims(token: str | None) -> dict:
    """Best-effort decode of a JWT payload (no signature check — see caller)."""
    if not token or token.count(".") < 2:
        return {}
    try:
        payload = token.split(".")[1]
        payload += "=" * (-len(payload) % 4)
        return json.loads(base64.urlsafe_b64decode(payload))
    except Exception:
        return {}


def _with_origin(url: str, origin: str) -> str:
    """Return `url` with its scheme+host replaced by `origin` (path/query kept).

    Used for the browser authorize redirect when a reverse proxy fronts the IdP
    for per-domain theming (e.g. Authentik Brands)."""
    o = urlsplit(origin)
    u = urlsplit(url)
    return urlunsplit((o.scheme or u.scheme, o.netloc or u.netloc, u.path, u.query, u.fragment))


async def get_current_user(
    session_id: str | None = Cookie(default=None),
    db: AsyncSession = Depends(get_db),
) -> User:
    if not session_id:
        raise HTTPException(status_code=401, detail="Not authenticated")
    result = await db.execute(
        select(Session).where(
            Session.id == session_id,
            Session.expires_at > datetime.now(timezone.utc),
        )
    )
    session = result.scalar_one_or_none()
    if not session:
        raise HTTPException(status_code=401, detail="Session expired")
    result = await db.execute(select(User).where(User.id == session.user_id))
    user = result.scalar_one_or_none()
    if not user:
        raise HTTPException(status_code=401, detail="User not found")
    if user.is_disabled:
        raise HTTPException(status_code=403, detail="This account has been disabled")

    # Throttled: only written when stale, so not a DB write on every request.
    now = datetime.now(timezone.utc)
    if session.last_seen is None or (now - session.last_seen) > timedelta(minutes=5):
        session.last_seen = now
        await db.commit()

    return user


async def require_admin(user: User = Depends(get_current_user)) -> User:
    if not user.is_admin:
        raise HTTPException(status_code=403, detail="Admin only")
    return user


async def require_dev(user: User = Depends(get_current_user)) -> User:
    """The service account with AUTOMATION_ACCOUNT_ROLE=dev. Anyone else gets a
    404, so the namespace isn't visible."""
    if not (settings.automation_account_is_dev and user.authentik_uid == _AUTOMATION_AUTHENTIK_UID):
        raise HTTPException(status_code=404, detail="Not Found")
    return user


async def _mint_session(
    db: AsyncSession,
    user_id: int,
    response: Response,
    *,
    id_token: str | None = None,
) -> str:
    """Create a Session row and set the session_id cookie — the single path
    every login (Authentik, local password, automation) funnels through."""
    session_id = secrets.token_urlsafe(32)
    db.add(Session(
        id=session_id,
        user_id=user_id,
        expires_at=datetime.now(timezone.utc) + timedelta(days=SESSION_TTL_DAYS),
        id_token=id_token,
    ))
    await db.commit()
    response.set_cookie(
        "session_id", session_id,
        httponly=True, samesite="lax", max_age=SESSION_TTL_DAYS * 86400,
    )
    return session_id


# ── Auth mode discovery (frontend renders login UI from this) ────────────────

@router.get("/config")
async def auth_config():
    return {
        "mode": settings.auth_mode,
        "oidc_enabled": settings.oidc_enabled,
        "oidc_provider_name": settings.oidc_provider_name,
        "local_enabled": settings.local_enabled,
        "allow_registration": settings.local_enabled and settings.allow_registration,
    }


# ── Local username / password auth ──────────────────────────────────────────

class RegisterIn(BaseModel):
    username: str = Field(min_length=2, max_length=32)
    email: str | None = None
    password: str = Field(min_length=8, max_length=256)
    # A valid invite token allows registering even when open registration is off.
    invite_token: str | None = None


class LoginIn(BaseModel):
    username: str
    password: str


@router.post("/register")
async def register(body: RegisterIn, response: Response, db: AsyncSession = Depends(get_db)):
    if not settings.local_enabled:
        raise HTTPException(status_code=404)
    if not settings.allow_registration:
        # An invite link is its own authorization to create an account.
        from .routers.invites import evaluate_invite
        _, _, reason = (
            await evaluate_invite(db, body.invite_token) if body.invite_token else (None, None, "no_invite")
        )
        if reason is not None:
            raise HTTPException(status_code=403, detail="Registration is disabled")
    username = body.username.strip()
    if not username or "/" in username or username.lower().startswith(LOCAL_UID_PREFIX):
        raise HTTPException(status_code=422, detail="Invalid username")

    uid = local_uid(username)
    clash = (await db.execute(
        select(User).where(
            (User.authentik_uid == uid) | (func.lower(User.username) == username.lower())
        )
    )).scalar_one_or_none()
    if clash:
        raise HTTPException(status_code=409, detail="That username is taken")

    # First account on a fresh instance bootstraps as admin.
    has_users = (await db.execute(select(User.id).limit(1))).first() is not None

    user = User(
        authentik_uid=uid,
        username=username,
        display_name=username,
        email=(body.email or "").strip() or None,
        password_hash=hash_password(body.password),
        is_admin=not has_users,
    )
    db.add(user)
    await db.flush()
    await _mint_session(db, user.id, response)
    return {"ok": True, "is_admin": user.is_admin}


class ChangePasswordIn(BaseModel):
    current_password: str = ""
    new_password: str = Field(min_length=8, max_length=256)


@router.post("/change-password")
async def change_password(
    body: ChangePasswordIn,
    user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    if not settings.local_enabled:
        raise HTTPException(status_code=404)
    # Users with an existing local password must prove it; an OIDC account
    # setting a password for the first time (password_hash is NULL) doesn't.
    if user.password_hash and not verify_password(user.password_hash, body.current_password):
        raise HTTPException(status_code=403, detail="Current password is wrong")
    user.password_hash = hash_password(body.new_password)
    await db.commit()
    return {"ok": True}


@router.post("/login-local")
async def login_local(body: LoginIn, response: Response, db: AsyncSession = Depends(get_db)):
    if not settings.local_enabled:
        raise HTTPException(status_code=404)
    user = (await db.execute(
        select(User).where(
            func.lower(User.username) == body.username.strip().lower(),
            User.password_hash.is_not(None),
        )
    )).scalar_one_or_none()
    # Same generic error whether the user is missing or the password is wrong.
    if not user or not verify_password(user.password_hash, body.password):
        raise HTTPException(status_code=401, detail="Wrong username or password")
    if user.is_disabled:
        raise HTTPException(status_code=403, detail="This account has been disabled")
    await _mint_session(db, user.id, response)
    return {"ok": True}


# ── OpenID Connect (any provider) ───────────────────────────────────────────

# ── Native app sign-in ──────────────────────────────────────────────────────
# The app opens /auth/app-login in the system browser; /callback stores a one-time
# code and redirects to the app's URL scheme. The app trades code + PKCE verifier
# for the session at /auth/app-exchange, so a code read from browser history is
# useless alone. Codes live in memory, work once, and expire after two minutes.

APP_CHALLENGE_COOKIE = "app_login_challenge"
APP_REDIRECT_COOKIE = "app_login_redirect"
APP_CODE_TTL = timedelta(minutes=2)
_app_codes: dict[str, tuple[str, str, datetime]] = {}  # code -> (session_id, challenge, expires)


def _prune_app_codes() -> None:
    now = datetime.now(timezone.utc)
    for c in [c for c, (_, _, exp) in _app_codes.items() if exp < now]:
        _app_codes.pop(c, None)


@router.get("/app-login")
async def app_login(challenge: str, redirect: str):
    if not settings.oidc_enabled or redirect not in settings.app_redirect_uri_set:
        raise HTTPException(status_code=400, detail="This app can't sign in here")
    if not (40 <= len(challenge) <= 64):
        raise HTTPException(status_code=400, detail="Bad challenge")
    response = await login()
    for name, value in ((APP_CHALLENGE_COOKIE, challenge), (APP_REDIRECT_COOKIE, redirect)):
        response.set_cookie(name, value, httponly=True, samesite="lax", max_age=600)
    return response


class AppExchangeIn(BaseModel):
    code: str
    verifier: str


@router.post("/app-exchange")
async def app_exchange(data: AppExchangeIn):
    _prune_app_codes()
    row = _app_codes.pop(data.code, None)  # one use, pass or fail
    if row is None:
        raise HTTPException(status_code=400, detail="Sign-in link expired, try again")
    session_id, challenge, _ = row
    digest = base64.urlsafe_b64encode(hashlib.sha256(data.verifier.encode()).digest()).rstrip(b"=").decode()
    if not secrets.compare_digest(digest, challenge):
        raise HTTPException(status_code=400, detail="Sign-in link expired, try again")
    return {"session_id": session_id}


def _app_handback(session_id: str, challenge: str, redirect: str) -> HTMLResponse:
    _prune_app_codes()
    code = secrets.token_urlsafe(32)
    _app_codes[code] = (session_id, challenge, datetime.now(timezone.utc) + APP_CODE_TTL)
    target = f"{redirect}?code={code}"
    # A page rather than a bare 302: browsers can drop an automatic jump to an
    # app scheme, so there's always a link to click as well.
    page = HTMLResponse(f"""<!doctype html><html><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1"><title>Signed in</title>
<style>body{{margin:0;min-height:100vh;display:flex;align-items:center;justify-content:center;background:#19130E;
color:#E6D7BE;font-family:Georgia,serif;text-align:center}}a{{display:inline-block;margin-top:18px;padding:12px 24px;
border-radius:8px;background:#8C2F2F;color:#fff;text-decoration:none;font-family:system-ui,sans-serif}}
p{{color:#B8A98F;font-size:14px;font-family:system-ui,sans-serif}}</style>
</head><body><div><h2>Signed in</h2><p>Returning to the app. You can close this tab.</p>
<a href="{html_lib.escape(target)}">Open the app</a></div>
<script>location.replace({json.dumps(target)})</script></body></html>""")
    page.delete_cookie(APP_CHALLENGE_COOKIE)
    page.delete_cookie(APP_REDIRECT_COOKIE)
    return page


@router.get("/login")
async def login():
    if not settings.oidc_enabled:
        raise HTTPException(status_code=404, detail="OIDC login is disabled")
    meta = await _oidc_metadata()
    authorize = meta["authorization_endpoint"]
    if settings.oidc_browser_origin:
        authorize = _with_origin(authorize, settings.oidc_browser_origin)
    params = {
        "client_id": settings.oidc_client_id,
        "redirect_uri": f"{settings.base_url}/api/auth/callback",
        "response_type": "code",
        "scope": settings.oidc_scopes,
    }
    sep = "&" if "?" in authorize else "?"
    response = RedirectResponse(f"{authorize}{sep}{urlencode(params)}")
    # Clear any half-finished app sign-in so this browser's session can't be handed to an app.
    response.delete_cookie(APP_CHALLENGE_COOKIE)
    response.delete_cookie(APP_REDIRECT_COOKIE)
    return response


@router.get("/callback")
async def callback(code: str, request: Request, db: AsyncSession = Depends(get_db)):
    if not settings.oidc_enabled:
        raise HTTPException(status_code=404, detail="OIDC login is disabled")
    meta = await _oidc_metadata()
    async with httpx.AsyncClient(timeout=15) as client:
        token_resp = await client.post(
            meta["token_endpoint"],
            data={
                "client_id": settings.oidc_client_id,
                "client_secret": settings.oidc_client_secret,
                "grant_type": "authorization_code",
                "code": code,
                "redirect_uri": f"{settings.base_url}/api/auth/callback",
            },
        )
        token_resp.raise_for_status()
        token_data = token_resp.json()
        access_token = token_data["access_token"]
        id_token = token_data.get("id_token")

        userinfo_resp = await client.get(
            meta["userinfo_endpoint"],
            headers={"Authorization": f"Bearer {access_token}"},
        )
        userinfo_resp.raise_for_status()
        userinfo = userinfo_resp.json()

    # Some providers (Authentik) put `groups` only in the id_token. It came straight
    # from the token endpoint over TLS, so its claims are trusted without a signature check.
    info = {**_decode_jwt_claims(id_token), **userinfo}

    # `sub` is the stable per-issuer subject id; stored in authentik_uid (a
    # legacy column name — it just holds "the external identity for this row").
    uid = info["sub"]
    username = info.get("preferred_username") or info.get("email") or uid
    # `.get("name", username)` only falls back on an absent claim, not an
    # empty-string one — some providers send name="" — so `or` is deliberate.
    display_name = info.get("name") or username
    email = info.get("email", "")
    groups = {str(g) for g in (info.get("groups") or [])}
    maps_admin = bool(settings.oidc_admin_group_set or settings.oidc_admin_email_set)
    is_admin = bool(groups & settings.oidc_admin_group_set) or (
        email.lower() in settings.oidc_admin_email_set
    )

    result = await db.execute(select(User).where(User.authentik_uid == uid))
    user = result.scalar_one_or_none()

    if not user:
        # With no group/email admin mapping configured, the first account on a
        # fresh instance bootstraps as admin (mirrors local registration).
        if not is_admin and not maps_admin:
            if (await db.execute(select(User.id).limit(1))).first() is None:
                is_admin = True
        user = User(
            authentik_uid=uid,
            username=username,
            display_name=display_name,
            email=email,
            is_admin=is_admin,
        )
        db.add(user)
        await db.flush()
    else:
        if user.is_disabled:
            raise HTTPException(status_code=403, detail="This account has been disabled")
        user.username = username
        user.display_name = display_name or user.display_name
        user.email = email
        # Only sync admin status from the IdP when an admin mapping is
        # configured; otherwise leave whatever an admin set in Sanctum.
        if maps_admin:
            user.is_admin = is_admin

    app_challenge = request.cookies.get(APP_CHALLENGE_COOKIE)
    app_redirect = request.cookies.get(APP_REDIRECT_COOKIE)
    if app_challenge and app_redirect in settings.app_redirect_uri_set:
        # Native app sign-in: the session goes to the app, not this browser.
        session_id = await _mint_session(db, user.id, Response(), id_token=id_token)
        return _app_handback(session_id, app_challenge, app_redirect)

    redirect = RedirectResponse(url="/", status_code=302)
    await _mint_session(db, user.id, redirect, id_token=id_token)
    return redirect


@router.get("/me")
async def me(user: User = Depends(get_current_user)):
    return {
        "id": user.id,
        "username": user.username,
        "display_name": user.display_name,
        "email": user.email,
        "is_admin": user.is_admin,
        # A local (password) account vs an OIDC one — the frontend shows the
        # change-password form only when this is true and local auth is on.
        "has_password": bool(user.password_hash),
        "local_auth": settings.local_enabled,
        "library_downloads_open": settings.library_download_policy == "all",
    }


class ProfileUpdate(BaseModel):
    display_name: str | None = Field(default=None, max_length=80)
    email: str | None = Field(default=None, max_length=254)


@router.patch("/me")
async def update_me(
    body: ProfileUpdate,
    user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    """Self-service profile edit. For OIDC accounts the IdP re-syncs
    display_name / email on the next sign-in, so this sticks only until then."""
    if body.display_name is not None:
        name = body.display_name.strip()
        user.display_name = name or user.username
    if body.email is not None:
        user.email = body.email.strip() or None
    await db.commit()
    return {
        "id": user.id,
        "username": user.username,
        "display_name": user.display_name,
        "email": user.email,
        "is_admin": user.is_admin,
        "has_password": bool(user.password_hash),
        "local_auth": settings.local_enabled,
        "library_downloads_open": settings.library_download_policy == "all",
    }


# ── Per-user preferences (generic JSON KV, server-synced UI state) ──────────

_PREF_KEYS = {"library.presets"}  # allow-list so this can't be a scratch dump


@router.get("/me/preferences")
async def get_preferences(
    user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    rows = (await db.execute(
        select(UserPreference).where(UserPreference.user_id == user.id)
    )).scalars().all()
    return {r.key: r.value for r in rows}


class PreferencePut(BaseModel):
    value: Any


@router.put("/me/preferences/{key}")
async def put_preference(
    key: str,
    body: PreferencePut,
    user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    if key not in _PREF_KEYS:
        raise HTTPException(status_code=400, detail="Unknown preference key")
    row = (await db.execute(
        select(UserPreference).where(
            UserPreference.user_id == user.id, UserPreference.key == key
        )
    )).scalar_one_or_none()
    if row:
        row.value = body.value
    else:
        db.add(UserPreference(user_id=user.id, key=key, value=body.value))
    await db.commit()
    return {"ok": True, "key": key, "value": body.value}


# ── Admin: account management ───────────────────────────────────────────────

def _auth_kind(uid: str) -> str:
    if uid.startswith(LOCAL_UID_PREFIX):
        return "local"
    if uid.startswith("agent:"):  # stored id of the service/automation account
        return "automation"
    return "sso"


async def _admin_count(db: AsyncSession) -> int:
    return (await db.execute(
        select(func.count()).select_from(User).where(
            User.is_admin == True, User.is_disabled == False  # noqa: E712
        )
    )).scalar_one()


@router.get("/users")
async def list_users(
    db: AsyncSession = Depends(get_db),
    _: User = Depends(require_admin),
):
    users = (await db.execute(select(User).order_by(User.created_at))).scalars().all()
    # Campaigns owned, per user — surfaced so an admin knows what a delete takes
    # with it (Campaign.owner_id cascades).
    from .models import Campaign, CampaignMember
    owned = dict((await db.execute(
        select(Campaign.owner_id, func.count()).group_by(Campaign.owner_id)
    )).all())
    member = dict((await db.execute(
        select(CampaignMember.user_id, func.count()).group_by(CampaignMember.user_id)
    )).all())
    return [
        {
            "id": u.id,
            "username": u.username,
            "display_name": u.display_name,
            "email": u.email,
            "is_admin": u.is_admin,
            "is_disabled": u.is_disabled,
            "auth_kind": _auth_kind(u.authentik_uid),
            "has_password": bool(u.password_hash),
            "campaigns_owned": owned.get(u.id, 0),
            "campaigns_joined": member.get(u.id, 0),
            "created_at": u.created_at.isoformat() if u.created_at else None,
        }
        for u in users
    ]


class AdminUserUpdate(BaseModel):
    is_admin: bool | None = None
    is_disabled: bool | None = None


@router.patch("/users/{user_id}")
async def admin_update_user(
    user_id: int,
    body: AdminUserUpdate,
    db: AsyncSession = Depends(get_db),
    me: User = Depends(require_admin),
):
    target = await db.get(User, user_id)
    if not target:
        raise HTTPException(status_code=404, detail="User not found")
    if target.id == me.id:
        raise HTTPException(status_code=400, detail="You can't change your own admin or disabled status")

    # Guard the last active admin — don't let the instance lock itself out.
    if (body.is_admin is False or body.is_disabled is True) and target.is_admin and not target.is_disabled:
        if await _admin_count(db) <= 1:
            raise HTTPException(status_code=400, detail="This is the last active admin")

    if body.is_admin is not None:
        target.is_admin = body.is_admin
    if body.is_disabled is not None:
        target.is_disabled = body.is_disabled
        if body.is_disabled:
            # Kill their live sessions so the change takes effect immediately.
            await db.execute(delete(Session).where(Session.user_id == target.id))
    await db.commit()
    return {"ok": True, "id": target.id, "is_admin": target.is_admin, "is_disabled": target.is_disabled}


@router.delete("/users/{user_id}", status_code=204)
async def admin_delete_user(
    user_id: int,
    db: AsyncSession = Depends(get_db),
    me: User = Depends(require_admin),
):
    target = await db.get(User, user_id)
    if not target:
        raise HTTPException(status_code=404, detail="User not found")
    if target.id == me.id:
        raise HTTPException(status_code=400, detail="You can't delete your own account here")
    if target.is_admin and not target.is_disabled and await _admin_count(db) <= 1:
        raise HTTPException(status_code=400, detail="This is the last active admin")
    # Campaign.owner_id / memberships / sessions / bookmarks / favorites all
    # cascade on the FK — deleting the row is enough.
    await db.delete(target)
    await db.commit()


@router.get("/users/search")
async def search_users(
    q: str,
    db: AsyncSession = Depends(get_db),
    _: User = Depends(get_current_user),
):
    """Account search for the game roster (GM adds players by account, not free text)."""
    if len(q.strip()) < 2:
        return []
    pattern = f"%{q.strip()}%"
    rows = (await db.execute(
        select(User).where(
            (User.username.ilike(pattern) | User.display_name.ilike(pattern))
            # The service/automation account isn't a real player — keep it
            # out of the "add a player to this game" picker.
            & ~User.authentik_uid.ilike("agent:%")
        ).limit(10)
    )).scalars().all()
    return [{"id": u.id, "username": u.username, "display_name": u.display_name} for u in rows]


@router.post("/logout")
async def logout(
    response: Response,
    session_id: str | None = Cookie(default=None),
    db: AsyncSession = Depends(get_db),
):
    id_token = None
    if session_id:
        result = await db.execute(select(Session).where(Session.id == session_id))
        session = result.scalar_one_or_none()
        if session:
            id_token = session.id_token
            await db.delete(session)
            await db.commit()
    response.delete_cookie("session_id")

    # Fetched via XHR, so a redirect here would be swallowed: the frontend navigates
    # to idp_logout_url itself. Ending the IdP session matters because prompt=login
    # only forces re-auth once per Authentik session. Local sessions get null.
    idp_logout_url = None
    if id_token and settings.oidc_enabled:
        try:
            end_session = (await _oidc_metadata()).get("end_session_endpoint")
        except Exception:
            end_session = None
        if end_session:
            params = {"id_token_hint": id_token}
            post_logout = settings.oidc_post_logout_redirect or settings.base_url
            if post_logout != "-":
                params["post_logout_redirect_uri"] = post_logout
            sep = "&" if "?" in end_session else "?"
            idp_logout_url = f"{end_session}{sep}{urlencode(params)}"
    return {"ok": True, "idp_logout_url": idp_logout_url}


# ── Service / automation account login (bypasses OIDC) ─────────────────────
# Off unless configured. Needs the secret in the URL and an anchor account with a
# live session in the last 3 hours; every failure returns the same 404. Access
# level comes from AUTOMATION_ACCOUNT_ROLE.

_AUTOMATION_USERNAME = "automation"
_AUTOMATION_AUTHENTIK_UID = "agent:automation"  # stable id — do not change
_AUTOMATION_SESSION_TTL_HOURS = 6
_AUTOMATION_ACTIVITY_WINDOW_HOURS = 3


@router.get("/automation/{secret}")
async def automation_login(secret: str, db: AsyncSession = Depends(get_db)):
    not_found = HTTPException(status_code=404)

    if not settings.automation_secret_key or not secrets.compare_digest(
        secret, settings.automation_secret_key
    ):
        raise not_found
    if not settings.automation_activity_username:
        raise not_found

    anchor = (await db.execute(
        select(User).where(
            func.lower(User.username) == settings.automation_activity_username.lower()
        )
    )).scalar_one_or_none()
    if not anchor:
        raise not_found

    cutoff = datetime.now(timezone.utc) - timedelta(hours=_AUTOMATION_ACTIVITY_WINDOW_HOURS)
    recent_session = (await db.execute(
        select(Session).where(
            Session.user_id == anchor.id,
            Session.last_seen.is_not(None),
            Session.last_seen > cutoff,
        ).limit(1)
    )).scalar_one_or_none()
    if not recent_session:
        raise not_found

    want_admin = settings.automation_account_is_admin
    svc_user = (await db.execute(
        select(User).where(User.authentik_uid == _AUTOMATION_AUTHENTIK_UID)
    )).scalar_one_or_none()
    if not svc_user:
        svc_user = User(
            authentik_uid=_AUTOMATION_AUTHENTIK_UID,
            username=_AUTOMATION_USERNAME,
            display_name="Automation",
            is_admin=want_admin,
        )
        db.add(svc_user)
        await db.flush()
    else:
        # env is the source of truth for the service account
        svc_user.is_admin = want_admin
        svc_user.username = _AUTOMATION_USERNAME
        if not svc_user.display_name:
            svc_user.display_name = "Automation"

    session_id = secrets.token_urlsafe(32)
    session = Session(
        id=session_id,
        user_id=svc_user.id,
        expires_at=datetime.now(timezone.utc)
        + timedelta(hours=_AUTOMATION_SESSION_TTL_HOURS),
    )
    db.add(session)
    await db.commit()

    # Redirect like a real login; the session id is still in Set-Cookie for scripted use.
    redirect = RedirectResponse(url="/", status_code=302)
    redirect.set_cookie(
        "session_id",
        session_id,
        httponly=True,
        samesite="lax",
        max_age=_AUTOMATION_SESSION_TTL_HOURS * 3600,
    )
    return redirect


# ── Authentik webhook: force re-auth on username/password change ───────────
# Sessions last 30 days without revalidation, so a rename or password change at the
# IdP updates the user here and deletes their sessions. Gated by a secret in the URL.

@router.post("/authentik-webhook/{secret}")
async def authentik_webhook(
    secret: str,
    request: Request,
    db: AsyncSession = Depends(get_db),
):
    if not settings.authentik_webhook_secret or not secrets.compare_digest(
        secret, settings.authentik_webhook_secret
    ):
        raise HTTPException(status_code=404)

    body = await request.json()
    # Authentik's default webhook body is the Notification, not the Event;
    # event_user_username is the user's current name. The rule already filters to user_write.
    username = body.get("event_user_username") or body.get("user_username")

    if not username:
        return {"ok": True, "skipped": True}

    async with httpx.AsyncClient() as client:
        resp = await client.get(
            f"{settings.authentik_base_url}/api/v3/core/users/",
            params={"username": username},
            headers={"Authorization": f"Bearer {settings.authentik_admin_token}"},
        )
        if resp.status_code != 200:
            # Don't 500: Authentik retries failed deliveries.
            return {"ok": False, "reason": f"authentik lookup {resp.status_code}"}
        results = resp.json().get("results", [])
        info = results[0] if results else {}

    uid = info.get("uid")
    if not uid:
        return {"ok": False, "reason": "no uid in authentik response"}

    result = await db.execute(select(User).where(User.authentik_uid == uid))
    user = result.scalar_one_or_none()
    if not user:
        # Not a Sanctum account (or hasn't logged in here yet) — nothing to do.
        return {"ok": True, "matched": False}

    user.username = info.get("username", user.username)
    user.display_name = info.get("name") or user.display_name
    user.email = info.get("email", user.email)

    await db.execute(delete(Session).where(Session.user_id == user.id))
    await db.commit()

    return {"ok": True, "matched": True, "user_id": user.id, "sessions_cleared": True}
