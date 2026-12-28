from pydantic import model_validator
from pydantic_settings import BaseSettings, SettingsConfigDict

class Settings(BaseSettings):
    supabase_url: str
    # Prefer the modern Supabase secret key (sb_secret_...). Legacy service_role still works.
    supabase_service_role_key: str = ""
    supabase_secret_key: str = ""
    paystack_secret_key: str = ""
    gemini_api_key: str = ""
    gemini_model: str = "gemini-2.5-flash"
    docs_url: str = ""
    docs_cache_seconds: int = 60
    paystack_public_key: str = ""
    paystack_base_url: str = "https://api.paystack.co"
    frontend_url: str = "http://localhost:5500"
    frontend_url_aliases: str = ""
    admin_emails: str = ""  # legacy STARLOG_ADMIN_EMAILS; treated as Super Admin
    super_admin_emails: str = ""  # legacy compatibility
    starlog_admin: str = ""
    admin_design: str = ""
    admin_web: str = ""
    admin_video: str = ""
    admin_email: str = ""
    currency: str = "NGN"
    referral_reward_ngn: int = 1000
    payout_amount_ngn: int = 1000
    max_recustomization_requests: int = 3
    referral_discount_percent: int = 8
    bank_name: str = "Paystack"
    bank_account_number: str = ""
    bank_account_name: str = ""
    design_preview_bucket: str = "design-previews"
    customer_upload_bucket: str = "customer-uploads"
    original_design_bucket: str = "original-design-files"
    model_config = SettingsConfigDict(env_file=".env", case_sensitive=False)

    @model_validator(mode="after")
    def resolve_supabase_secret(self):
        # Spec: connect with Supabase Secret Key (sb_secret_...), not only legacy service_role.
        secret = (self.supabase_secret_key or self.supabase_service_role_key or "").strip()
        if not secret:
            raise ValueError(
                "Set SUPABASE_SECRET_KEY (sb_secret_...) or legacy SUPABASE_SERVICE_ROLE_KEY"
            )
        self.supabase_service_role_key = secret
        self.supabase_secret_key = secret
        return self

    @property
    def allowed_origins(self):
        return [x.strip().rstrip('/') for x in (self.frontend_url + ',' + self.frontend_url_aliases).split(',') if x.strip()]

settings = Settings()
