-- Run this once in Supabase SQL Editor to enable affiliate link management.
CREATE TABLE IF NOT EXISTS public.affiliate_links (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  title TEXT NOT NULL CHECK (length(trim(title)) BETWEEN 1 AND 160),
  url TEXT NOT NULL CHECK (url ~* '^https?://'),
  search_terms TEXT[] NOT NULL DEFAULT '{}',
  is_active BOOLEAN NOT NULL DEFAULT true,
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_affiliate_links_active ON public.affiliate_links(is_active);
CREATE INDEX IF NOT EXISTS idx_affiliate_links_search_terms ON public.affiliate_links USING GIN(search_terms);
CREATE OR REPLACE FUNCTION public.affiliate_links_set_updated_at()
RETURNS TRIGGER LANGUAGE plpgsql SET search_path = public AS $$
BEGIN NEW.updated_at = now(); RETURN NEW; END; $$;
DROP TRIGGER IF EXISTS trg_affiliate_links_updated ON public.affiliate_links;
CREATE TRIGGER trg_affiliate_links_updated BEFORE UPDATE ON public.affiliate_links
FOR EACH ROW EXECUTE FUNCTION public.affiliate_links_set_updated_at();
ALTER TABLE public.affiliate_links ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS affiliate_links_admin_only ON public.affiliate_links;
CREATE POLICY affiliate_links_admin_only ON public.affiliate_links FOR ALL TO authenticated
USING (EXISTS (SELECT 1 FROM public.admins a WHERE a.user_id = auth.uid()))
WITH CHECK (EXISTS (SELECT 1 FROM public.admins a WHERE a.user_id = auth.uid()));
GRANT ALL ON public.affiliate_links TO service_role;
