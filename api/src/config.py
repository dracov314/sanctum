import logging

from pydantic import AliasChoices, Field
from pydantic_settings import BaseSettings

log = logging.getLogger("sanctum.config")


class Settings(BaseSettings):
    postgres_password: str
    discord_bot_token: str = ""   # Lorekeeper bot only
    secret_key: str
    base_url: str            # https://sanctum.example.com

    # Auth mode: "local" (username/password, the default), "oidc" or "both".
    auth_mode: str = "both"
    allow_registration: bool = True   # gates POST /auth/register

    # ── OpenID Connect (any compliant provider) ─────────────────────────────
    # Endpoints come from the issuer's discovery document. AUTHENTIK_* names still work.
    oidc_issuer: str = Field(
        default="",
        validation_alias=AliasChoices("oidc_issuer", "authentik_issuer"),
    )
    oidc_client_id: str = Field(
        default="",
        validation_alias=AliasChoices("oidc_client_id", "authentik_client_id"),
    )
    oidc_client_secret: str = Field(
        default="",
        validation_alias=AliasChoices("oidc_client_secret", "authentik_client_secret"),
    )
    oidc_scopes: str = "openid profile email"
    oidc_provider_name: str = "SSO"        # login button: "Sign in with {name}"
    oidc_admin_groups: str = ""            # comma-separated; a matching `groups` claim value → admin
    oidc_admin_emails: str = ""            # comma list; a matching email → admin
    # Optional origin for the browser authorize redirect only, when a proxy fronts the IdP.
    oidc_browser_origin: str = ""
    # Post-logout redirect; must be registered on the provider. Default base_url, "-" omits it.
    oidc_post_logout_redirect: str = ""
    # Native app sign-in: comma-separated redirect URIs (app URL schemes). Empty = off.
    app_redirect_uris: str = ""

    # Authentik "user_write" webhook (optional, Authentik-specific) — forces a
    # Sanctum re-login after a rename/password change at the IdP.
    authentik_base_url: str = ""  # https://id.example.com
    # Per-file upload ceilings (MiB). Campaign files / banners / character
    # sheets / wiki-markdown share the first; admin book-PDF uploads the second.
    max_upload_mb: int = 25
    max_book_upload_mb: int = 300
    # Who can pull a raw library PDF / a whole-system ZIP:
    #   "admin"  — admins only (default; reading still open to everyone via the
    #              server-rendered page images)
    #   "all"    — any signed-in user (a trusted private instance)
    library_download_policy: str = "admin"
    library_path: str = "/library"
    thumbnails_path: str = "/thumbnails"  # legacy pre-migration thumbnails, read-only fallback
    book_thumbnails_path: str = "/data/book_thumbnails"  # Sanctum's own generated thumbnails
    page_cache_path: str = "/data/page_cache"  # rendered reader page images (webp)
    campaign_files_path: str = "/data/campaign_files"
    bot_api_key: str = ""

    # ── Service / automation account (optional) ──────────────────────────────
    # A machine login for CI or monitoring. Off unless both settings below are set.
    automation_secret_key: str = Field(
        default="",
        validation_alias=AliasChoices("automation_secret_key", "agent_secret_key"),
    )
    # Login only works while this account has had a session in the last few hours. Unset = off.
    automation_activity_username: str = Field(
        default="",
        validation_alias=AliasChoices("automation_activity_username", "agent_activity_username"),
    )
    # "user" (default), "admin", or "dev" (admin + the /api/dev diagnostics).
    automation_account_role: str = "user"

    authentik_webhook_secret: str = ""  # gates POST /auth/authentik-webhook/{secret}
    authentik_admin_token: str = ""     # read-only (view_user only) service-account token, for the webhook's user lookup

    # ntfy notifications; blank = off. http://ntfy on the shared network, else the public URL.
    ntfy_url: str = ""
    ntfy_token: str = ""
    ntfy_topic: str = "sanctum-uploads"

    @property
    def database_url(self) -> str:
        return f"postgresql+asyncpg://sanctum:{self.postgres_password}@postgres:5432/sanctum"

    @property
    def oidc_enabled(self) -> bool:
        return (
            self.auth_mode in ("oidc", "both")
            and bool(self.oidc_issuer)
            and bool(self.oidc_client_id)
        )

    @property
    def local_enabled(self) -> bool:
        return self.auth_mode in ("local", "both")

    @property
    def app_redirect_uri_set(self) -> set[str]:
        return {u.strip() for u in self.app_redirect_uris.split(",") if u.strip()}

    @property
    def oidc_admin_group_set(self) -> set[str]:
        # Comma-separated only — group names can contain spaces
        # (e.g. Authentik's default "authentik Admins").
        return {g.strip() for g in self.oidc_admin_groups.split(",") if g.strip()}

    @property
    def oidc_admin_email_set(self) -> set[str]:
        return {e.strip().lower() for e in self.oidc_admin_emails.split(",") if e.strip()}

    @property
    def automation_account_role_resolved(self) -> str:
        role = (self.automation_account_role or "user").strip().lower()
        if role not in ("user", "admin", "dev"):
            log.warning("AUTOMATION_ACCOUNT_ROLE=%r is not user/admin/dev; using 'user'", role)
            return "user"
        return role

    @property
    def automation_account_is_admin(self) -> bool:
        return self.automation_account_role_resolved in ("admin", "dev")

    @property
    def automation_account_is_dev(self) -> bool:
        return self.automation_account_role_resolved == "dev"

    class Config:
        env_file = ".env"


settings = Settings()
