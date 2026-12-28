-- Affiliate product images + advertisements + first-purchase referral discount support.
-- Safe to run more than once.

-- Affiliate links: store fetched or uploaded product image
ALTER TABLE public.affiliate_links
  ADD COLUMN IF NOT EXISTS image_url TEXT;

-- Optional: track who last set the image
ALTER TABLE public.affiliate_links
  ADD COLUMN IF NOT EXISTS image_source TEXT;

-- Public advertisements (Home + Market carousel)
CREATE TABLE IF NOT EXISTS public.advertisements (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  title TEXT NOT NULL CHECK (length(trim(title)) BETWEEN 1 AND 120),
  target_url TEXT NOT NULL CHECK (target_url ~* '^https?://'),
  image_url TEXT NOT NULL DEFAULT '',
  is_active BOOLEAN NOT NULL DEFAULT true,
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_advertisements_active ON public.advertisements(is_active, created_at DESC);
CREATE OR REPLACE FUNCTION public.advertisements_set_updated_at()
RETURNS TRIGGER LANGUAGE plpgsql SET search_path = public AS $$
BEGIN NEW.updated_at = now(); RETURN NEW; END; $$;
DROP TRIGGER IF EXISTS trg_advertisements_updated ON public.advertisements;
CREATE TRIGGER trg_advertisements_updated BEFORE UPDATE ON public.advertisements
FOR EACH ROW EXECUTE FUNCTION public.advertisements_set_updated_at();
ALTER TABLE public.advertisements ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS advertisements_admin_only ON public.advertisements;
CREATE POLICY advertisements_admin_only ON public.advertisements FOR ALL TO authenticated
USING (EXISTS (SELECT 1 FROM public.admins a WHERE a.user_id = auth.uid()))
WITH CHECK (EXISTS (SELECT 1 FROM public.admins a WHERE a.user_id = auth.uid()));
-- Public read of active ads is done via the backend service role, not direct client RLS.
GRANT ALL ON public.advertisements TO service_role;
GRANT SELECT ON public.advertisements TO authenticated;

-- First-purchase referral discount metadata on orders (price is already the discounted total)
ALTER TABLE public.orders
  ADD COLUMN IF NOT EXISTS discount_percent NUMERIC(5,2) NOT NULL DEFAULT 0;
ALTER TABLE public.orders
  ADD COLUMN IF NOT EXISTS list_price NUMERIC(12,2);
