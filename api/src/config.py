import logging

from pydantic import AliasChoices, Field
from pydantic_settings import BaseSettings

log = logging.getLogger("sanctum.config")


class Settings(BaseSettings):
    postgres_password: str
    discord_bot_token: str = ""
    secret_key: str
    base_url: str

    auth_mode: str = "both"
    allow_registration: bool = True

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
    oidc_provider_name: str = "SSO"
    oidc_admin_groups: str = ""
    oidc_admin_emails: str = ""
    oidc_browser_origin: str = ""
    oidc_post_logout_redirect: str = ""

    authentik_base_url: str = ""
    max_upload_mb: int = 25
    max_book_upload_mb: int = 300
    library_download_policy: str = "admin"
    library_path: str = "/library"
    thumbnails_path: str = "/thumbnails"
    book_thumbnails_path: str = "/data/book_thumbnails"
    page_cache_path: str = "/data/page_cache"
    campaign_files_path: str = "/data/campaign_files"
    bot_api_key: str = ""

    automation_secret_key: str = Field(
        default="",
        validation_alias=AliasChoices("automation_secret_key", "agent_secret_key"),
    )
    automation_activity_username: str = Field(
        default="",
        validation_alias=AliasChoices("automation_activity_username", "agent_activity_username"),
    )
    automation_account_role: str = "user"

    authentik_webhook_secret: str = ""
    authentik_admin_token: str = ""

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
    def oidc_admin_group_set(self) -> set[str]:
        return {g.strip() for g in self.oidc_admin_groups.split(",") if g.strip()}

    @property
    def oidc_admin_email_set(self) -> set[str]:
        return {e.strip().lower() for e in self.oidc_admin_emails.split(",") if e.strip()}

    @property
    def automation_account_is_admin(self) -> bool:
        """Resolve automation_account_role to an is_admin flag for the account.
        'dev' is not available yet — warn and treat as the least-privileged
        'user' rather than silently granting admin."""
        role = (self.automation_account_role or "user").strip().lower()
        if role == "admin":
            return True
        if role == "dev":
            log.warning(
                "AUTOMATION_ACCOUNT_ROLE='dev' is not available yet "
                "(the diagnostics tooling ships in a later release); the "
                "service account is running as 'user'. Set 'admin' if you "
                "need elevated access now."
            )
            return False
        return False

    class Config:
        env_file = ".env"


settings = Settings()
