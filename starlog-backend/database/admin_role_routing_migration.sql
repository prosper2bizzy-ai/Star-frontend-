-- Additive administrator-role and service-routing migration.
-- Run after the existing Starlog schema and admin_security_management_migration.sql.
DO $$ BEGIN
  ALTER TYPE public.admin_role ADD VALUE IF NOT EXISTS 'graphics_admin';
  ALTER TYPE public.admin_role ADD VALUE IF NOT EXISTS 'web_admin';
  ALTER TYPE public.admin_role ADD VALUE IF NOT EXISTS 'video_admin';
  ALTER TYPE public.admin_role ADD VALUE IF NOT EXISTS 'email_admin';
EXCEPTION WHEN duplicate_object THEN NULL;
END $$;

CREATE TABLE IF NOT EXISTS public.service_requests (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  service_type TEXT NOT NULL CHECK (service_type IN ('graphics','web','video','email')),
  business_id UUID,
  title TEXT NOT NULL,
  description TEXT NOT NULL DEFAULT '',
  request_data JSONB NOT NULL DEFAULT '{}'::jsonb,
  status TEXT NOT NULL DEFAULT 'Pending' CHECK (status IN ('Pending','In Progress','Awaiting Customer','Completed','Cancelled')),
  assigned_admin_role public.admin_role NOT NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_service_requests_role_status ON public.service_requests(assigned_admin_role,status,created_at DESC);
CREATE INDEX IF NOT EXISTS idx_service_requests_user ON public.service_requests(user_id,created_at DESC);
ALTER TABLE public.service_requests ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.service_requests FROM anon, authenticated;
GRANT ALL ON public.service_requests TO service_role;

-- Contact-form messages are readable/triageable only through the trusted backend.
REVOKE SELECT, UPDATE, DELETE ON public.contact_messages FROM anon, authenticated;
GRANT ALL ON public.contact_messages TO service_role;

ALTER TABLE public.contact_messages
  ADD COLUMN IF NOT EXISTS admin_reply TEXT,
  ADD COLUMN IF NOT EXISTS replied_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  ADD COLUMN IF NOT EXISTS replied_at TIMESTAMPTZ;
