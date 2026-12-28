-- ============ shared helpers ============
CREATE OR REPLACE FUNCTION public.set_updated_at()
RETURNS TRIGGER LANGUAGE plpgsql SET search_path = public AS $$
BEGIN NEW.updated_at = now(); RETURN NEW; END; $$;

CREATE TYPE public.admin_role AS ENUM ('admin','super_admin');

-- ============ profiles (users) ============
CREATE TABLE public.profiles (
  id UUID PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
  full_name TEXT NOT NULL DEFAULT '',
  email TEXT UNIQUE,
  phone TEXT,
  profile_picture TEXT,
  referral_code TEXT NOT NULL UNIQUE,
  referred_by UUID REFERENCES public.profiles(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT profiles_email_valid CHECK (email IS NULL OR email ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$'),
  CONSTRAINT profiles_no_self_referral CHECK (referred_by IS NULL OR referred_by <> id)
);
CREATE INDEX idx_profiles_email ON public.profiles (lower(email));
CREATE INDEX idx_profiles_referral_code ON public.profiles (referral_code);
CREATE INDEX idx_profiles_referred_by ON public.profiles (referred_by);
CREATE TRIGGER trg_profiles_updated BEFORE UPDATE ON public.profiles
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

GRANT SELECT, INSERT, UPDATE ON public.profiles TO authenticated;
GRANT ALL ON public.profiles TO service_role;
ALTER TABLE public.profiles ENABLE ROW LEVEL SECURITY;

-- ============ admins ============
CREATE TABLE public.admins (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id UUID NOT NULL UNIQUE REFERENCES auth.users(id) ON DELETE CASCADE,
  username TEXT NOT NULL UNIQUE,
  email TEXT NOT NULL,
  role public.admin_role NOT NULL DEFAULT 'admin',
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT admins_email_valid CHECK (email ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$')
);
CREATE INDEX idx_admins_user_id ON public.admins (user_id);
CREATE TRIGGER trg_admins_updated BEFORE UPDATE ON public.admins
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

GRANT SELECT, INSERT, UPDATE, DELETE ON public.admins TO authenticated;
GRANT ALL ON public.admins TO service_role;
ALTER TABLE public.admins ENABLE ROW LEVEL SECURITY;

-- role checks (security definer -> no RLS recursion)
CREATE OR REPLACE FUNCTION public.is_admin(_user_id UUID)
RETURNS BOOLEAN LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT EXISTS (SELECT 1 FROM public.admins WHERE user_id = _user_id);
$$;

CREATE OR REPLACE FUNCTION public.is_super_admin(_user_id UUID)
RETURNS BOOLEAN LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT EXISTS (SELECT 1 FROM public.admins WHERE user_id = _user_id AND role = 'super_admin');
$$;

-- profile policies
CREATE POLICY "profiles_select_own" ON public.profiles FOR SELECT TO authenticated
  USING (id = auth.uid() OR public.is_admin(auth.uid()));
CREATE POLICY "profiles_insert_own" ON public.profiles FOR INSERT TO authenticated
  WITH CHECK (id = auth.uid());
CREATE POLICY "profiles_update_own" ON public.profiles FOR UPDATE TO authenticated
  USING (id = auth.uid() OR public.is_admin(auth.uid()))
  WITH CHECK (id = auth.uid() OR public.is_admin(auth.uid()));

-- admin policies
CREATE POLICY "admins_select" ON public.admins FOR SELECT TO authenticated
  USING (user_id = auth.uid() OR public.is_admin(auth.uid()));
CREATE POLICY "admins_manage" ON public.admins FOR ALL TO authenticated
  USING (public.is_super_admin(auth.uid()))
  WITH CHECK (public.is_super_admin(auth.uid()));

-- ============ auto-provision profile on signup ============
CREATE OR REPLACE FUNCTION public.generate_referral_code()
RETURNS TEXT LANGUAGE plpgsql SET search_path = public AS $$
DECLARE code TEXT;
BEGIN
  LOOP
    code := 'STAR' || upper(substr(replace(gen_random_uuid()::text,'-',''),1,6));
    EXIT WHEN NOT EXISTS (SELECT 1 FROM public.profiles WHERE referral_code = code);
  END LOOP;
  RETURN code;
END; $$;

CREATE OR REPLACE FUNCTION public.handle_new_user()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE ref_code TEXT; referrer UUID;
BEGIN
  ref_code := NULLIF(trim(NEW.raw_user_meta_data ->> 'referral_code'), '');
  IF ref_code IS NOT NULL THEN
    SELECT id INTO referrer FROM public.profiles WHERE referral_code = upper(ref_code);
  END IF;
  IF referrer = NEW.id THEN referrer := NULL; END IF;

  INSERT INTO public.profiles (id, full_name, email, phone, referral_code, referred_by)
  VALUES (
    NEW.id,
    COALESCE(NEW.raw_user_meta_data ->> 'full_name', ''),
    NEW.email,
    COALESCE(NEW.raw_user_meta_data ->> 'phone', NEW.phone),
    public.generate_referral_code(),
    referrer
  )
  ON CONFLICT (id) DO NOTHING;
  RETURN NEW;
END; $$;

CREATE TRIGGER on_auth_user_created
  AFTER INSERT ON auth.users
  FOR EACH ROW EXECUTE FUNCTION public.handle_new_user();
REVOKE ALL ON FUNCTION public.handle_new_user() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.generate_referral_code() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.is_admin(UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.is_super_admin(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.is_admin(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION public.is_super_admin(UUID) TO authenticated;

CREATE EXTENSION IF NOT EXISTS pg_trgm;

CREATE TABLE public.categories (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  name TEXT NOT NULL UNIQUE CHECK (length(trim(name)) > 0),
  slug TEXT NOT NULL UNIQUE,
  description TEXT,
  image TEXT,
  sort_order INTEGER NOT NULL DEFAULT 0,
  is_active BOOLEAN NOT NULL DEFAULT true,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE TRIGGER trg_categories_updated BEFORE UPDATE ON public.categories
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();
GRANT SELECT ON public.categories TO anon;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.categories TO authenticated;
GRANT ALL ON public.categories TO service_role;
ALTER TABLE public.categories ENABLE ROW LEVEL SECURITY;
CREATE POLICY "categories_public_read" ON public.categories FOR SELECT TO anon, authenticated USING (is_active);
CREATE POLICY "categories_admin_all" ON public.categories FOR ALL TO authenticated
  USING (public.is_admin(auth.uid())) WITH CHECK (public.is_admin(auth.uid()));

CREATE TABLE public.subcategories (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  category_id UUID NOT NULL REFERENCES public.categories(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (length(trim(name)) > 0),
  slug TEXT NOT NULL,
  description TEXT,
  image TEXT,
  sort_order INTEGER NOT NULL DEFAULT 0,
  is_active BOOLEAN NOT NULL DEFAULT true,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (category_id, name),
  UNIQUE (category_id, slug)
);
CREATE INDEX idx_subcategories_category_id ON public.subcategories (category_id);
CREATE TRIGGER trg_subcategories_updated BEFORE UPDATE ON public.subcategories
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();
GRANT SELECT ON public.subcategories TO anon;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.subcategories TO authenticated;
GRANT ALL ON public.subcategories TO service_role;
ALTER TABLE public.subcategories ENABLE ROW LEVEL SECURITY;
CREATE POLICY "subcategories_public_read" ON public.subcategories FOR SELECT TO anon, authenticated USING (is_active);
CREATE POLICY "subcategories_admin_all" ON public.subcategories FOR ALL TO authenticated
  USING (public.is_admin(auth.uid())) WITH CHECK (public.is_admin(auth.uid()));

CREATE TABLE public.templates (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  category_id UUID NOT NULL REFERENCES public.categories(id) ON DELETE RESTRICT,
  subcategory_id UUID REFERENCES public.subcategories(id) ON DELETE SET NULL,
  title TEXT NOT NULL CHECK (length(trim(title)) > 0),
  slug TEXT NOT NULL UNIQUE,
  description TEXT,
  keywords TEXT[] NOT NULL DEFAULT '{}',
  orientation TEXT NOT NULL DEFAULT 'Portrait' CHECK (orientation IN ('Portrait','Landscape','Square')),
  preview_image TEXT,
  original_design_file TEXT,
  price NUMERIC(12,2) NOT NULL DEFAULT 6300 CHECK (price >= 0),
  currency TEXT NOT NULL DEFAULT 'NGN',
  rating NUMERIC(2,1) NOT NULL DEFAULT 0 CHECK (rating >= 0 AND rating <= 5),
  number_of_sales INTEGER NOT NULL DEFAULT 0 CHECK (number_of_sales >= 0),
  number_of_downloads INTEGER NOT NULL DEFAULT 0 CHECK (number_of_downloads >= 0),
  is_featured BOOLEAN NOT NULL DEFAULT false,
  is_active BOOLEAN NOT NULL DEFAULT true,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX idx_templates_category_id ON public.templates (category_id);
CREATE INDEX idx_templates_subcategory_id ON public.templates (subcategory_id);
CREATE INDEX idx_templates_price ON public.templates (price);
CREATE INDEX idx_templates_rating ON public.templates (rating DESC);
CREATE INDEX idx_templates_created_at ON public.templates (created_at DESC);
CREATE INDEX idx_templates_popular ON public.templates (number_of_sales DESC);
CREATE INDEX idx_templates_featured ON public.templates (is_featured) WHERE is_active;
CREATE INDEX idx_templates_keywords ON public.templates USING GIN (keywords);
CREATE INDEX idx_templates_title_trgm ON public.templates USING GIN (title gin_trgm_ops);
CREATE INDEX idx_templates_description_trgm ON public.templates USING GIN (description gin_trgm_ops);
CREATE TRIGGER trg_templates_updated BEFORE UPDATE ON public.templates
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

GRANT SELECT (id, category_id, subcategory_id, title, slug, description, keywords, orientation,
  preview_image, price, currency, rating, number_of_sales, number_of_downloads,
  is_featured, is_active, created_at, updated_at) ON public.templates TO anon, authenticated;
GRANT INSERT, UPDATE, DELETE ON public.templates TO authenticated;
GRANT ALL ON public.templates TO service_role;
ALTER TABLE public.templates ENABLE ROW LEVEL SECURITY;
CREATE POLICY "templates_public_read" ON public.templates FOR SELECT TO anon, authenticated USING (is_active);
CREATE POLICY "templates_admin_all" ON public.templates FOR ALL TO authenticated
  USING (public.is_admin(auth.uid())) WITH CHECK (public.is_admin(auth.uid()));

CREATE OR REPLACE FUNCTION public.search_templates(
  q TEXT DEFAULT NULL,
  p_category TEXT DEFAULT NULL,
  p_subcategory TEXT DEFAULT NULL,
  min_price NUMERIC DEFAULT NULL,
  max_price NUMERIC DEFAULT NULL,
  min_rating NUMERIC DEFAULT NULL,
  sort TEXT DEFAULT 'relevance',
  page_limit INTEGER DEFAULT 24,
  page_offset INTEGER DEFAULT 0
)
RETURNS TABLE (
  id UUID, title TEXT, slug TEXT, description TEXT, keywords TEXT[], orientation TEXT,
  preview_image TEXT, price NUMERIC, currency TEXT, rating NUMERIC,
  number_of_sales INTEGER, number_of_downloads INTEGER, is_featured BOOLEAN,
  category_name TEXT, subcategory_name TEXT, created_at TIMESTAMPTZ, score REAL
)
LANGUAGE sql STABLE SECURITY INVOKER SET search_path = public AS $$
  SELECT t.id, t.title, t.slug, t.description, t.keywords, t.orientation,
         t.preview_image, t.price, t.currency, t.rating,
         t.number_of_sales, t.number_of_downloads, t.is_featured,
         c.name, s.name, t.created_at,
         (CASE WHEN q IS NULL OR trim(q) = '' THEN 0
              ELSE greatest(
                similarity(t.title, q),
                CASE WHEN t.title ILIKE '%' || q || '%' THEN 0.9 ELSE 0 END,
                CASE WHEN c.name ILIKE '%' || q || '%' THEN 0.6 ELSE 0 END,
                CASE WHEN coalesce(s.name,'') ILIKE '%' || q || '%' THEN 0.7 ELSE 0 END,
                CASE WHEN array_to_string(t.keywords,' ') ILIKE '%' || q || '%' THEN 0.5 ELSE 0 END,
                CASE WHEN coalesce(t.description,'') ILIKE '%' || q || '%' THEN 0.3 ELSE 0 END
              ) END)::real AS score
  FROM public.templates t
  JOIN public.categories c ON c.id = t.category_id
  LEFT JOIN public.subcategories s ON s.id = t.subcategory_id
  WHERE t.is_active
    AND (p_category IS NULL OR c.name = p_category OR c.slug = p_category)
    AND (p_subcategory IS NULL OR s.name = p_subcategory OR s.slug = p_subcategory)
    AND (min_price IS NULL OR t.price >= min_price)
    AND (max_price IS NULL OR t.price <= max_price)
    AND (min_rating IS NULL OR t.rating >= min_rating)
    AND (
      q IS NULL OR trim(q) = ''
      OR t.title ILIKE '%' || q || '%'
      OR coalesce(t.description,'') ILIKE '%' || q || '%'
      OR c.name ILIKE '%' || q || '%'
      OR coalesce(s.name,'') ILIKE '%' || q || '%'
      OR array_to_string(t.keywords,' ') ILIKE '%' || q || '%'
    )
  ORDER BY
    CASE WHEN sort = 'price_low' THEN t.price END ASC NULLS LAST,
    CASE WHEN sort = 'price_high' THEN -t.price END ASC NULLS LAST,
    CASE WHEN sort = 'rating' THEN -t.rating END ASC NULLS LAST,
    CASE WHEN sort = 'popular' THEN -t.number_of_sales END ASC NULLS LAST,
    CASE WHEN sort = 'newest' THEN t.created_at END DESC NULLS LAST,
    CASE WHEN sort NOT IN ('price_low','price_high','rating','popular','newest') THEN
      -(CASE WHEN q IS NULL OR trim(q) = '' THEN 0
             ELSE greatest(similarity(t.title, q), CASE WHEN t.title ILIKE '%' || q || '%' THEN 0.9 ELSE 0 END) END) END ASC NULLS LAST,
    t.created_at DESC
  LIMIT greatest(1, least(coalesce(page_limit,24), 100)) OFFSET greatest(0, coalesce(page_offset,0));
$$;
GRANT EXECUTE ON FUNCTION public.search_templates(TEXT,TEXT,TEXT,NUMERIC,NUMERIC,NUMERIC,TEXT,INTEGER,INTEGER) TO anon, authenticated;

INSERT INTO public.categories (name, slug, description, sort_order) VALUES
 ('Logos','logos','Business, brand and mascot logo designs',1),
 ('Flyers','flyers','Print and digital flyers for every occasion',2),
 ('Posters','posters','Event, movie and campaign posters',3),
 ('Business Cards','business-cards','Corporate, luxury and minimalist cards',4),
 ('Wedding Designs','wedding-designs','Invitations, programmes and wedding stationery',5),
 ('Calendars','calendars','Wall, desk and corporate calendars',6),
 ('Social Media Designs','social-media-designs','Posts, covers and thumbnails',7),
 ('Banners','banners','Roll-up, web and event banners',8),
 ('Invitations','invitations','Birthday, wedding and party invitations',9),
 ('Certificates','certificates','Award, training and school certificates',10),
 ('Branding','branding','Letterheads, ID cards and company profiles',11),
 ('Packaging','packaging','Labels, boxes and product packaging',12),
 ('Marketing Materials','marketing-materials','Brochures, catalogues and menus',13),
 ('Clothing Designs','clothing-designs','T-shirt, hoodie and jersey prints',14),
 ('Book & Print','book-print','Book, magazine and eBook covers',15),
 ('Digital Products','digital-products','Presentation, CV and planner templates',16);

INSERT INTO public.subcategories (category_id, name, slug, sort_order)
SELECT c.id, x.name, lower(regexp_replace(x.name,'[^a-zA-Z0-9]+','-','g')), x.ord
FROM (VALUES
 ('Logos','Business Logos',1),('Logos','Brand Logos',2),('Logos','Gaming Logos',3),('Logos','Sports Logos',4),
 ('Logos','Church Logos',5),('Logos','School Logos',6),('Logos','Monogram Logos',7),('Logos','Mascot Logos',8),
 ('Flyers','Business Flyers',1),('Flyers','Church Flyers',2),('Flyers','Event Flyers',3),('Flyers','Birthday Flyers',4),
 ('Flyers','Real Estate Flyers',5),('Flyers','Promotional Flyers',6),('Flyers','Burial Flyers',7),
 ('Posters','Event Posters',1),('Posters','Movie Posters',2),('Posters','Campaign Posters',3),
 ('Posters','School Posters',4),('Posters','Church Posters',5),('Posters','Product Posters',6),
 ('Business Cards','Standard Business Cards',1),('Business Cards','Luxury Business Cards',2),
 ('Business Cards','Minimalist Business Cards',3),('Business Cards','Corporate Business Cards',4),
 ('Wedding Designs','Wedding Invitations',1),('Wedding Designs','Save-the-Date Cards',2),('Wedding Designs','RSVP Cards',3),
 ('Wedding Designs','Wedding Programs',4),('Wedding Designs','Thank You Cards',5),
 ('Calendars','Wall Calendars',1),('Calendars','Desk Calendars',2),('Calendars','Business Calendars',3),('Calendars','Church Calendars',4),
 ('Social Media Designs','Instagram Posts',1),('Social Media Designs','Facebook Posts',2),('Social Media Designs','TikTok Covers',3),
 ('Social Media Designs','YouTube Thumbnails',4),('Social Media Designs','LinkedIn Banners',5),('Social Media Designs','X Posts',6),
 ('Banners','Roll-up Banners',1),('Banners','Web Banners',2),('Banners','Event Banners',3),('Banners','Church Banners',4),('Banners','Business Banners',5),
 ('Invitations','Birthday Invitations',1),('Invitations','Wedding Invitations',2),('Invitations','Baby Shower Invitations',3),
 ('Invitations','Graduation Invitations',4),('Invitations','Party Invitations',5),
 ('Certificates','Award Certificates',1),('Certificates','Training Certificates',2),('Certificates','School Certificates',3),('Certificates','Appreciation Certificates',4),
 ('Branding','Letterheads',1),('Branding','Envelopes',2),('Branding','ID Cards',3),('Branding','Email Signatures',4),('Branding','Company Profiles',5),
 ('Packaging','Product Labels',1),('Packaging','Bottle Labels',2),('Packaging','Box Packaging',3),('Packaging','Food Packaging',4),('Packaging','Cosmetic Packaging',5),
 ('Marketing Materials','Brochures',1),('Marketing Materials','Catalogues',2),('Marketing Materials','Menus',3),
 ('Marketing Materials','Price Lists',4),('Marketing Materials','Roll-up Stands',5),
 ('Clothing Designs','T-Shirt Designs',1),('Clothing Designs','Hoodie Designs',2),('Clothing Designs','Jersey Designs',3),('Clothing Designs','Cap Designs',4),
 ('Book & Print','Book Covers',1),('Book & Print','Magazine Covers',2),('Book & Print','eBook Covers',3),('Book & Print','Notebooks',4),
 ('Digital Products','Presentation Templates',1),('Digital Products','CV/Resume Templates',2),('Digital Products','Invoice Templates',3),
 ('Digital Products','Planner Templates',4),('Digital Products','Business Proposal Templates',5)
) AS x(cat, name, ord)
JOIN public.categories c ON c.name = x.cat;
CREATE TYPE public.order_status AS ENUM ('Pending','Paid','In Progress','Completed','Cancelled');
CREATE TYPE public.request_status AS ENUM ('Pending','Reviewing','In Progress','Completed','Cancelled');
CREATE TYPE public.payment_status AS ENUM ('Pending','Successful','Failed','Refunded');
CREATE TYPE public.reward_status AS ENUM ('Pending','Credited','Cancelled');

-- ============ orders ============
CREATE TABLE public.orders (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id UUID NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  template_id UUID NOT NULL REFERENCES public.templates(id) ON DELETE RESTRICT,
  total_price NUMERIC(12,2) NOT NULL CHECK (total_price >= 0),
  currency TEXT NOT NULL DEFAULT 'NGN',
  order_status public.order_status NOT NULL DEFAULT 'Pending',
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX idx_orders_user_id ON public.orders (user_id);
CREATE INDEX idx_orders_template_id ON public.orders (template_id);
CREATE INDEX idx_orders_status ON public.orders (order_status);
CREATE INDEX idx_orders_created_at ON public.orders (created_at DESC);
CREATE TRIGGER trg_orders_updated BEFORE UPDATE ON public.orders FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();
GRANT SELECT, INSERT, UPDATE ON public.orders TO authenticated;
GRANT ALL ON public.orders TO service_role;
ALTER TABLE public.orders ENABLE ROW LEVEL SECURITY;
CREATE POLICY "orders_select_own" ON public.orders FOR SELECT TO authenticated
  USING (user_id = auth.uid() OR public.is_admin(auth.uid()));
CREATE POLICY "orders_insert_own" ON public.orders FOR INSERT TO authenticated
  WITH CHECK (user_id = auth.uid());
CREATE POLICY "orders_update_admin" ON public.orders FOR UPDATE TO authenticated
  USING (public.is_admin(auth.uid())) WITH CHECK (public.is_admin(auth.uid()));

-- ============ custom design requests ============
CREATE TABLE public.custom_requests (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  order_id UUID NOT NULL REFERENCES public.orders(id) ON DELETE CASCADE,
  user_id UUID NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  instructions TEXT NOT NULL CHECK (length(trim(instructions)) > 0),
  uploaded_logo TEXT,
  uploaded_image TEXT,
  additional_files TEXT[] NOT NULL DEFAULT '{}',
  status public.request_status NOT NULL DEFAULT 'Pending',
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX idx_custom_requests_order_id ON public.custom_requests (order_id);
CREATE INDEX idx_custom_requests_user_id ON public.custom_requests (user_id);
CREATE TRIGGER trg_custom_requests_updated BEFORE UPDATE ON public.custom_requests FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();
GRANT SELECT, INSERT, UPDATE ON public.custom_requests TO authenticated;
GRANT ALL ON public.custom_requests TO service_role;
ALTER TABLE public.custom_requests ENABLE ROW LEVEL SECURITY;
CREATE POLICY "custom_requests_select_own" ON public.custom_requests FOR SELECT TO authenticated
  USING (user_id = auth.uid() OR public.is_admin(auth.uid()));
CREATE POLICY "custom_requests_insert_own" ON public.custom_requests FOR INSERT TO authenticated
  WITH CHECK (user_id = auth.uid() AND EXISTS (SELECT 1 FROM public.orders o WHERE o.id = order_id AND o.user_id = auth.uid()));
CREATE POLICY "custom_requests_update" ON public.custom_requests FOR UPDATE TO authenticated
  USING (public.is_admin(auth.uid()) OR (user_id = auth.uid() AND status = 'Pending'))
  WITH CHECK (public.is_admin(auth.uid()) OR user_id = auth.uid());

-- ============ payments ============
CREATE TABLE public.payments (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  order_id UUID NOT NULL REFERENCES public.orders(id) ON DELETE CASCADE,
  user_id UUID NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  amount NUMERIC(12,2) NOT NULL CHECK (amount >= 0),
  currency TEXT NOT NULL DEFAULT 'NGN',
  payment_method TEXT,
  transaction_reference TEXT NOT NULL UNIQUE,
  payment_status public.payment_status NOT NULL DEFAULT 'Pending',
  payment_date TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX idx_payments_order_id ON public.payments (order_id);
CREATE INDEX idx_payments_user_id ON public.payments (user_id);
CREATE INDEX idx_payments_status ON public.payments (payment_status);
CREATE INDEX idx_payments_reference ON public.payments (transaction_reference);
GRANT SELECT ON public.payments TO authenticated;
GRANT ALL ON public.payments TO service_role;
ALTER TABLE public.payments ENABLE ROW LEVEL SECURITY;
CREATE POLICY "payments_select_own" ON public.payments FOR SELECT TO authenticated
  USING (user_id = auth.uid() OR public.is_admin(auth.uid()));

-- ============ completed designs ============
CREATE TABLE public.completed_designs (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  order_id UUID NOT NULL REFERENCES public.orders(id) ON DELETE CASCADE,
  user_id UUID NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  design_file TEXT NOT NULL,
  file_name TEXT NOT NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX idx_completed_designs_order_id ON public.completed_designs (order_id);
CREATE INDEX idx_completed_designs_user_id ON public.completed_designs (user_id);
GRANT SELECT ON public.completed_designs TO authenticated;
GRANT INSERT, UPDATE, DELETE ON public.completed_designs TO authenticated;
GRANT ALL ON public.completed_designs TO service_role;
ALTER TABLE public.completed_designs ENABLE ROW LEVEL SECURITY;
CREATE POLICY "completed_designs_select_own" ON public.completed_designs FOR SELECT TO authenticated
  USING (public.is_admin(auth.uid()) OR EXISTS (
    SELECT 1 FROM public.orders o WHERE o.id = order_id AND o.user_id = auth.uid() AND o.order_status IN ('Paid','In Progress','Completed')
  ));
CREATE POLICY "completed_designs_admin_write" ON public.completed_designs FOR ALL TO authenticated
  USING (public.is_admin(auth.uid())) WITH CHECK (public.is_admin(auth.uid()));

-- ============ referrals ============
CREATE TABLE public.referrals (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  referrer_user_id UUID NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  referred_user_id UUID NOT NULL UNIQUE REFERENCES public.profiles(id) ON DELETE CASCADE,
  referral_code TEXT NOT NULL,
  reward_amount NUMERIC(12,2) NOT NULL DEFAULT 1000 CHECK (reward_amount >= 0),
  reward_status public.reward_status NOT NULL DEFAULT 'Pending',
  purchase_verified BOOLEAN NOT NULL DEFAULT false,
  qualifying_order_id UUID REFERENCES public.orders(id) ON DELETE SET NULL,
  purchase_date TIMESTAMPTZ,
  rewarded_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT referrals_no_self CHECK (referrer_user_id <> referred_user_id),
  CONSTRAINT referrals_reward_needs_purchase CHECK (reward_status <> 'Credited' OR purchase_verified)
);
CREATE INDEX idx_referrals_referrer ON public.referrals (referrer_user_id);
CREATE INDEX idx_referrals_code ON public.referrals (referral_code);
CREATE INDEX idx_referrals_status ON public.referrals (reward_status);
GRANT SELECT ON public.referrals TO authenticated;
GRANT ALL ON public.referrals TO service_role;
ALTER TABLE public.referrals ENABLE ROW LEVEL SECURITY;
CREATE POLICY "referrals_select_own" ON public.referrals FOR SELECT TO authenticated
  USING (referrer_user_id = auth.uid() OR referred_user_id = auth.uid() OR public.is_admin(auth.uid()));
CREATE POLICY "referrals_admin_manage" ON public.referrals FOR UPDATE TO authenticated
  USING (public.is_admin(auth.uid())) WITH CHECK (public.is_admin(auth.uid()));

-- ============ notifications ============
CREATE TABLE public.notifications (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id UUID NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  title TEXT NOT NULL,
  message TEXT NOT NULL,
  type TEXT NOT NULL DEFAULT 'info',
  is_read BOOLEAN NOT NULL DEFAULT false,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX idx_notifications_user_id ON public.notifications (user_id, created_at DESC);
CREATE INDEX idx_notifications_unread ON public.notifications (user_id) WHERE NOT is_read;
GRANT SELECT, UPDATE ON public.notifications TO authenticated;
GRANT ALL ON public.notifications TO service_role;
ALTER TABLE public.notifications ENABLE ROW LEVEL SECURITY;
CREATE POLICY "notifications_select_own" ON public.notifications FOR SELECT TO authenticated
  USING (user_id = auth.uid() OR public.is_admin(auth.uid()));
CREATE POLICY "notifications_update_own" ON public.notifications FOR UPDATE TO authenticated
  USING (user_id = auth.uid()) WITH CHECK (user_id = auth.uid());

-- ============ contact messages ============
CREATE TABLE public.contact_messages (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  name TEXT NOT NULL CHECK (length(trim(name)) > 0),
  email TEXT NOT NULL CHECK (email ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$'),
  subject TEXT,
  message TEXT NOT NULL CHECK (length(trim(message)) > 0),
  status TEXT NOT NULL DEFAULT 'New' CHECK (status IN ('New','Read','Replied','Closed')),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX idx_contact_messages_status ON public.contact_messages (status, created_at DESC);
GRANT INSERT ON public.contact_messages TO anon, authenticated;
GRANT SELECT, UPDATE, DELETE ON public.contact_messages TO authenticated;
GRANT ALL ON public.contact_messages TO service_role;
ALTER TABLE public.contact_messages ENABLE ROW LEVEL SECURITY;
CREATE POLICY "contact_messages_insert_any" ON public.contact_messages FOR INSERT TO anon, authenticated WITH CHECK (true);
CREATE POLICY "contact_messages_admin_read" ON public.contact_messages FOR SELECT TO authenticated USING (public.is_admin(auth.uid()));
CREATE POLICY "contact_messages_admin_manage" ON public.contact_messages FOR UPDATE TO authenticated
  USING (public.is_admin(auth.uid())) WITH CHECK (public.is_admin(auth.uid()));
CREATE POLICY "contact_messages_admin_delete" ON public.contact_messages FOR DELETE TO authenticated USING (public.is_admin(auth.uid()));

-- ============ app settings ============
CREATE TABLE public.app_settings (
  key TEXT PRIMARY KEY,
  value TEXT,
  description TEXT,
  is_public BOOLEAN NOT NULL DEFAULT true,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE TRIGGER trg_app_settings_updated BEFORE UPDATE ON public.app_settings FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();
GRANT SELECT ON public.app_settings TO anon, authenticated;
GRANT INSERT, UPDATE, DELETE ON public.app_settings TO authenticated;
GRANT ALL ON public.app_settings TO service_role;
ALTER TABLE public.app_settings ENABLE ROW LEVEL SECURITY;
CREATE POLICY "app_settings_public_read" ON public.app_settings FOR SELECT TO anon, authenticated USING (is_public);
CREATE POLICY "app_settings_admin_all" ON public.app_settings FOR ALL TO authenticated
  USING (public.is_admin(auth.uid())) WITH CHECK (public.is_admin(auth.uid()));

INSERT INTO public.app_settings (key, value, description) VALUES
 ('social_tiktok','https://www.tiktok.com/@starlog','TikTok profile'),
 ('social_facebook','https://facebook.com/starlog','Facebook page'),
 ('social_telegram','https://t.me/starlog','Telegram channel'),
 ('social_whatsapp','https://whatsapp.com/channel/starlog','WhatsApp channel'),
 ('social_youtube','https://youtube.com/@starlog','YouTube channel'),
 ('social_instagram','https://instagram.com/starlog','Instagram profile'),
 ('social_x','https://x.com/starlog','X (Twitter) profile'),
 ('referral_reward_amount','1000','Reward per verified referral (NGN)'),
 ('referral_program_enabled','true','Whether the referral programme is active');

-- ============ referral creation on signup ============
CREATE OR REPLACE FUNCTION public.create_referral_on_profile()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE amount NUMERIC; enabled TEXT;
BEGIN
  IF NEW.referred_by IS NULL OR NEW.referred_by = NEW.id THEN RETURN NEW; END IF;
  SELECT value INTO enabled FROM public.app_settings WHERE key = 'referral_program_enabled';
  IF coalesce(enabled,'true') <> 'true' THEN RETURN NEW; END IF;
  SELECT coalesce(value::numeric, 1000) INTO amount FROM public.app_settings WHERE key = 'referral_reward_amount';
  INSERT INTO public.referrals (referrer_user_id, referred_user_id, referral_code, reward_amount)
  SELECT NEW.referred_by, NEW.id, p.referral_code, coalesce(amount, 1000)
  FROM public.profiles p WHERE p.id = NEW.referred_by
  ON CONFLICT (referred_user_id) DO NOTHING;
  RETURN NEW;
END; $$;
REVOKE ALL ON FUNCTION public.create_referral_on_profile() FROM PUBLIC, anon, authenticated;
CREATE TRIGGER trg_profiles_referral AFTER INSERT ON public.profiles
  FOR EACH ROW EXECUTE FUNCTION public.create_referral_on_profile();

-- ============ payment verification -> order, notifications, referral reward ============
CREATE OR REPLACE FUNCTION public.handle_payment_change()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE paid_count INTEGER;
BEGIN
  IF NEW.payment_status = 'Successful' AND (TG_OP = 'INSERT' OR OLD.payment_status <> 'Successful') THEN
    UPDATE public.orders SET order_status = 'Paid' WHERE id = NEW.order_id AND order_status = 'Pending';
    UPDATE public.templates t SET number_of_sales = t.number_of_sales + 1
      WHERE t.id = (SELECT template_id FROM public.orders WHERE id = NEW.order_id);

    INSERT INTO public.notifications (user_id, title, message, type)
    VALUES (NEW.user_id, 'Payment successful',
            'We received your payment of ' || NEW.currency || ' ' || NEW.amount || '. Your order is now being processed.',
            'payment_success');

    -- referral reward: only on the referred user's FIRST verified purchase, once
    SELECT count(*) INTO paid_count FROM public.payments
      WHERE user_id = NEW.user_id AND payment_status = 'Successful';
    IF paid_count <= 1 THEN
      UPDATE public.referrals r
         SET purchase_verified = true,
             qualifying_order_id = NEW.order_id,
             purchase_date = coalesce(NEW.payment_date, now()),
             reward_status = 'Credited',
             rewarded_at = now()
       WHERE r.referred_user_id = NEW.user_id
         AND r.reward_status = 'Pending'
         AND r.referrer_user_id <> NEW.user_id;

      INSERT INTO public.notifications (user_id, title, message, type)
      SELECT r.referrer_user_id, 'Referral reward earned',
             'Your referral completed their first purchase. NGN ' || r.reward_amount || ' has been credited to your rewards.',
             'referral_reward'
      FROM public.referrals r
      WHERE r.referred_user_id = NEW.user_id AND r.rewarded_at IS NOT NULL AND r.qualifying_order_id = NEW.order_id;
    END IF;
  END IF;

  IF NEW.payment_status = 'Failed' AND (TG_OP = 'INSERT' OR OLD.payment_status <> 'Failed') THEN
    INSERT INTO public.notifications (user_id, title, message, type)
    VALUES (NEW.user_id, 'Payment failed', 'Your payment could not be completed. Please try again.', 'payment_failed');
  END IF;

  IF NEW.payment_status = 'Refunded' AND (TG_OP = 'UPDATE' AND OLD.payment_status <> 'Refunded') THEN
    UPDATE public.orders SET order_status = 'Cancelled' WHERE id = NEW.order_id;
    UPDATE public.referrals SET reward_status = 'Cancelled', purchase_verified = false, rewarded_at = NULL
      WHERE qualifying_order_id = NEW.order_id;
  END IF;

  RETURN NEW;
END; $$;
REVOKE ALL ON FUNCTION public.handle_payment_change() FROM PUBLIC, anon, authenticated;
CREATE TRIGGER trg_payments_verified AFTER INSERT OR UPDATE ON public.payments
  FOR EACH ROW EXECUTE FUNCTION public.handle_payment_change();

-- ============ order status notifications ============
CREATE OR REPLACE FUNCTION public.notify_order_status()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF TG_OP = 'INSERT' THEN
    INSERT INTO public.notifications (user_id, title, message, type)
    VALUES (NEW.user_id, 'Order created', 'Your order has been created and is awaiting payment.', 'new_order');
  ELSIF NEW.order_status <> OLD.order_status THEN
    INSERT INTO public.notifications (user_id, title, message, type)
    VALUES (NEW.user_id, 'Order ' || NEW.order_status,
            'Your order status changed to ' || NEW.order_status || '.',
            CASE WHEN NEW.order_status = 'Completed' THEN 'design_completed' ELSE 'order_update' END);
  END IF;
  RETURN NEW;
END; $$;
REVOKE ALL ON FUNCTION public.notify_order_status() FROM PUBLIC, anon, authenticated;
CREATE TRIGGER trg_orders_notify AFTER INSERT OR UPDATE OF order_status ON public.orders
  FOR EACH ROW EXECUTE FUNCTION public.notify_order_status();

-- ============ admin referral overview ============
CREATE OR REPLACE VIEW public.referral_overview
WITH (security_invoker = true) AS
SELECT r.id, r.referral_code, r.reward_amount, r.reward_status, r.purchase_verified,
       r.qualifying_order_id, r.purchase_date, r.rewarded_at, r.created_at,
       rp.full_name AS referrer_name, rp.email AS referrer_email,
       dp.full_name AS referred_name, dp.email AS referred_email
FROM public.referrals r
JOIN public.profiles rp ON rp.id = r.referrer_user_id
JOIN public.profiles dp ON dp.id = r.referred_user_id;
GRANT SELECT ON public.referral_overview TO authenticated;
-- profile pictures: readable by anyone, writable by owner (path: <user_id>/filename)
CREATE POLICY "profile_pictures_read" ON storage.objects FOR SELECT TO anon, authenticated
  USING (bucket_id = 'profile-pictures');
CREATE POLICY "profile_pictures_write_own" ON storage.objects FOR INSERT TO authenticated
  WITH CHECK (bucket_id = 'profile-pictures' AND (storage.foldername(name))[1] = auth.uid()::text);
CREATE POLICY "profile_pictures_update_own" ON storage.objects FOR UPDATE TO authenticated
  USING (bucket_id = 'profile-pictures' AND (storage.foldername(name))[1] = auth.uid()::text);
CREATE POLICY "profile_pictures_delete_own" ON storage.objects FOR DELETE TO authenticated
  USING (bucket_id = 'profile-pictures' AND (storage.foldername(name))[1] = auth.uid()::text);

-- design previews: public read, admin write
CREATE POLICY "design_previews_read" ON storage.objects FOR SELECT TO anon, authenticated
  USING (bucket_id = 'design-previews');
CREATE POLICY "design_previews_admin_write" ON storage.objects FOR ALL TO authenticated
  USING (bucket_id = 'design-previews' AND public.is_admin(auth.uid()))
  WITH CHECK (bucket_id = 'design-previews' AND public.is_admin(auth.uid()));

-- Hot Pick images are admin-managed but publicly readable. Reuse the design-previews bucket for storage.


-- original design files: admins only
CREATE POLICY "original_files_admin_only" ON storage.objects FOR ALL TO authenticated
  USING (bucket_id = 'original-design-files' AND public.is_admin(auth.uid()))
  WITH CHECK (bucket_id = 'original-design-files' AND public.is_admin(auth.uid()));

-- customer uploads: owner folder, admins can read all
CREATE POLICY "customer_uploads_own" ON storage.objects FOR ALL TO authenticated
  USING (bucket_id = 'customer-uploads' AND ((storage.foldername(name))[1] = auth.uid()::text OR public.is_admin(auth.uid())))
  WITH CHECK (bucket_id = 'customer-uploads' AND ((storage.foldername(name))[1] = auth.uid()::text OR public.is_admin(auth.uid())));

-- completed designs: owner read only, admin write
CREATE POLICY "completed_designs_owner_read" ON storage.objects FOR SELECT TO authenticated
  USING (bucket_id = 'completed-designs' AND ((storage.foldername(name))[1] = auth.uid()::text OR public.is_admin(auth.uid())));
CREATE POLICY "completed_designs_admin_write" ON storage.objects FOR ALL TO authenticated
  USING (bucket_id = 'completed-designs' AND public.is_admin(auth.uid()))
  WITH CHECK (bucket_id = 'completed-designs' AND public.is_admin(auth.uid()));
-- 1. Level type + helper
CREATE TYPE public.design_level AS ENUM ('SIMPLE','CLASSIC','PREMIUM','SUPA');

CREATE OR REPLACE FUNCTION public.price_for_level(_level public.design_level)
RETURNS numeric LANGUAGE sql IMMUTABLE SET search_path = public AS $$
  SELECT CASE _level
    WHEN 'SIMPLE'  THEN 5000::numeric
    WHEN 'CLASSIC' THEN 6300::numeric
    WHEN 'PREMIUM' THEN 8000::numeric
    WHEN 'SUPA'    THEN 10000::numeric
  END;
$$;

-- 2. Templates: reuse existing price column, add level + explicit override flag
ALTER TABLE public.templates
  ADD COLUMN complexity_level public.design_level NOT NULL DEFAULT 'CLASSIC',
  ADD COLUMN price_override boolean NOT NULL DEFAULT false;

UPDATE public.templates SET complexity_level =
  CASE WHEN price < 5500 THEN 'SIMPLE'::public.design_level
       WHEN price >= 6000 THEN 'PREMIUM'::public.design_level
       ELSE 'CLASSIC'::public.design_level END;

UPDATE public.templates
   SET price = public.price_for_level(complexity_level), currency = 'NGN'
 WHERE price_override = false;

CREATE OR REPLACE FUNCTION public.enforce_template_price()
RETURNS trigger LANGUAGE plpgsql SET search_path = public AS $$
BEGIN
  IF NEW.price_override IS NOT TRUE THEN
    NEW.price := public.price_for_level(NEW.complexity_level);
    NEW.currency := 'NGN';
  END IF;
  RETURN NEW;
END; $$;

CREATE TRIGGER trg_templates_price
BEFORE INSERT OR UPDATE ON public.templates
FOR EACH ROW EXECUTE FUNCTION public.enforce_template_price();

CREATE INDEX IF NOT EXISTS idx_templates_complexity_level ON public.templates(complexity_level);

-- 3. Orders: snapshot the level + authoritative price, and freeze both afterwards
ALTER TABLE public.orders ADD COLUMN complexity_level public.design_level;

UPDATE public.orders o SET complexity_level = t.complexity_level
  FROM public.templates t WHERE t.id = o.template_id AND o.complexity_level IS NULL;

CREATE OR REPLACE FUNCTION public.set_order_price_from_template()
RETURNS trigger LANGUAGE plpgsql SET search_path = public AS $$
DECLARE t_price numeric; t_level public.design_level; t_currency text;
BEGIN
  SELECT price, complexity_level, currency INTO t_price, t_level, t_currency
    FROM public.templates WHERE id = NEW.template_id;
  IF t_price IS NULL THEN
    RAISE EXCEPTION 'Unknown design %', NEW.template_id;
  END IF;
  NEW.total_price := t_price;
  NEW.complexity_level := t_level;
  NEW.currency := coalesce(t_currency, 'NGN');
  RETURN NEW;
END; $$;

CREATE TRIGGER trg_orders_price_insert
BEFORE INSERT ON public.orders
FOR EACH ROW EXECUTE FUNCTION public.set_order_price_from_template();

CREATE OR REPLACE FUNCTION public.freeze_order_price()
RETURNS trigger LANGUAGE plpgsql SET search_path = public AS $$
BEGIN
  NEW.total_price := OLD.total_price;
  NEW.currency := OLD.currency;
  NEW.complexity_level := OLD.complexity_level;
  NEW.template_id := OLD.template_id;
  RETURN NEW;
END; $$;

CREATE TRIGGER trg_orders_price_freeze
BEFORE UPDATE ON public.orders
FOR EACH ROW EXECUTE FUNCTION public.freeze_order_price();

-- 4. Search: filter by level, return level, keep everything else working
DROP FUNCTION IF EXISTS public.search_templates(text, text, text, numeric, numeric, numeric, text, integer, integer);

CREATE OR REPLACE FUNCTION public.search_templates(
  q text DEFAULT NULL,
  p_category text DEFAULT NULL,
  p_subcategory text DEFAULT NULL,
  min_price numeric DEFAULT NULL,
  max_price numeric DEFAULT NULL,
  min_rating numeric DEFAULT NULL,
  sort text DEFAULT 'relevance',
  page_limit integer DEFAULT 24,
  page_offset integer DEFAULT 0,
  p_level text DEFAULT NULL
)
RETURNS TABLE(id uuid, title text, slug text, description text, keywords text[], orientation text,
  preview_image text, price numeric, currency text, complexity_level public.design_level,
  rating numeric, number_of_sales integer, number_of_downloads integer, is_featured boolean,
  category_name text, subcategory_name text, created_at timestamptz, score real)
LANGUAGE sql STABLE SET search_path = public AS $$
  SELECT t.id, t.title, t.slug, t.description, t.keywords, t.orientation,
         t.preview_image, t.price, t.currency, t.complexity_level, t.rating,
         t.number_of_sales, t.number_of_downloads, t.is_featured,
         c.name, s.name, t.created_at,
         (CASE WHEN q IS NULL OR trim(q) = '' THEN 0
              ELSE greatest(
                similarity(t.title, q),
                CASE WHEN t.title ILIKE '%' || q || '%' THEN 0.9 ELSE 0 END,
                CASE WHEN c.name ILIKE '%' || q || '%' THEN 0.6 ELSE 0 END,
                CASE WHEN coalesce(s.name,'') ILIKE '%' || q || '%' THEN 0.7 ELSE 0 END,
                CASE WHEN array_to_string(t.keywords,' ') ILIKE '%' || q || '%' THEN 0.5 ELSE 0 END,
                CASE WHEN coalesce(t.description,'') ILIKE '%' || q || '%' THEN 0.3 ELSE 0 END
              ) END)::real AS score
  FROM public.templates t
  JOIN public.categories c ON c.id = t.category_id
  LEFT JOIN public.subcategories s ON s.id = t.subcategory_id
  WHERE t.is_active
    AND (p_category IS NULL OR c.name = p_category OR c.slug = p_category)
    AND (p_subcategory IS NULL OR s.name = p_subcategory OR s.slug = p_subcategory)
    AND (p_level IS NULL OR trim(p_level) = '' OR t.complexity_level = upper(trim(p_level))::public.design_level)
    AND (min_price IS NULL OR t.price >= min_price)
    AND (max_price IS NULL OR t.price <= max_price)
    AND (min_rating IS NULL OR t.rating >= min_rating)
    AND (
      q IS NULL OR trim(q) = ''
      OR t.title ILIKE '%' || q || '%'
      OR coalesce(t.description,'') ILIKE '%' || q || '%'
      OR c.name ILIKE '%' || q || '%'
      OR coalesce(s.name,'') ILIKE '%' || q || '%'
      OR array_to_string(t.keywords,' ') ILIKE '%' || q || '%'
    )
  ORDER BY
    CASE WHEN sort = 'price_low' THEN t.price END ASC NULLS LAST,
    CASE WHEN sort = 'price_high' THEN -t.price END ASC NULLS LAST,
    CASE WHEN sort = 'level_low' THEN t.price END ASC NULLS LAST,
    CASE WHEN sort = 'level_high' THEN -t.price END ASC NULLS LAST,
    CASE WHEN sort = 'popular' THEN -t.number_of_sales END ASC NULLS LAST,
    CASE WHEN sort = 'newest' THEN t.created_at END DESC NULLS LAST,
    CASE WHEN sort NOT IN ('price_low','price_high','level_low','level_high','popular','newest') THEN
      -(CASE WHEN q IS NULL OR trim(q) = '' THEN 0
             ELSE greatest(similarity(t.title, q), CASE WHEN t.title ILIKE '%' || q || '%' THEN 0.9 ELSE 0 END) END) END ASC NULLS LAST,
    t.created_at DESC
  LIMIT greatest(1, least(coalesce(page_limit,24), 100)) OFFSET greatest(0, coalesce(page_offset,0));
$$;

GRANT EXECUTE ON FUNCTION public.search_templates(text,text,text,numeric,numeric,numeric,text,integer,integer,text) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.price_for_level(public.design_level) TO anon, authenticated;
CREATE OR REPLACE FUNCTION public.price_for_level(_level public.design_level)
RETURNS numeric LANGUAGE sql IMMUTABLE SET search_path = public AS $$
  SELECT CASE _level
    WHEN 'SIMPLE'  THEN 5000::numeric
    WHEN 'CLASSIC' THEN 6300::numeric
    WHEN 'PREMIUM' THEN 8000::numeric
    WHEN 'SUPA'    THEN 10000::numeric
  END;
$$;


-- Authoritative category/subcategory level rules. Backend and order trigger use these rules.
CREATE OR REPLACE FUNCTION public.level_allowed_for_product(_category_id UUID, _subcategory_id UUID, _level public.design_level)
RETURNS boolean LANGUAGE plpgsql STABLE SET search_path = public AS $$
DECLARE c text; s text;
BEGIN
  SELECT name INTO c FROM public.categories WHERE id=_category_id;
  SELECT name INTO s FROM public.subcategories WHERE id=_subcategory_id;
  IF c IN ('Logos','Clothing Designs') THEN RETURN _level IN ('PREMIUM','SUPA'); END IF;
  IF c='Digital Products' AND lower(coalesce(s,''))='presentation templates' THEN RETURN _level IN ('PREMIUM','SUPA'); END IF;
  IF c='Flyers' AND _level='SUPA' THEN RETURN false; END IF;
  IF lower(coalesce(s,''))='wedding invitations' AND _level='SUPA' THEN RETURN false; END IF;
  IF c='Certificates' THEN RETURN _level IN ('CLASSIC','PREMIUM'); END IF;
  RETURN true;
END; $$;
GRANT EXECUTE ON FUNCTION public.level_allowed_for_product(UUID,UUID,public.design_level) TO anon, authenticated, service_role;

-- ============ hot picks ============
CREATE TABLE IF NOT EXISTS public.hot_picks (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  design_id UUID REFERENCES public.templates(id) ON DELETE SET NULL,
  title TEXT,
  description TEXT,
  image_url TEXT,
  display_order INTEGER NOT NULL DEFAULT 1 CHECK (display_order BETWEEN 1 AND 10),
  is_active BOOLEAN NOT NULL DEFAULT true,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT hot_picks_design_unique UNIQUE (design_id)
);
ALTER TABLE public.hot_picks ADD CONSTRAINT hot_picks_slot_chk CHECK (display_order BETWEEN 1 AND 10);
CREATE INDEX IF NOT EXISTS idx_hot_picks_active_order ON public.hot_picks(is_active, display_order);
CREATE UNIQUE INDEX IF NOT EXISTS uq_hot_picks_display_order ON public.hot_picks(display_order);
ALTER TABLE public.hot_picks ENABLE ROW LEVEL SECURITY;
GRANT SELECT ON public.hot_picks TO anon, authenticated;
GRANT ALL ON public.hot_picks TO service_role;
CREATE POLICY "hot_picks_public_read" ON public.hot_picks FOR SELECT TO anon, authenticated USING (is_active = true);
CREATE POLICY "hot_picks_admin_manage" ON public.hot_picks FOR ALL TO authenticated USING (public.is_admin(auth.uid())) WITH CHECK (public.is_admin(auth.uid()));
CREATE TRIGGER trg_hot_picks_updated BEFORE UPDATE ON public.hot_picks FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();
INSERT INTO public.hot_picks (display_order, title, description, image_url, is_active)
SELECT g, 'Hot Pick ' || g, 'Upload the image for this homepage slot from the Starlog admin page.', NULL, true
FROM generate_series(1,10) AS g
ON CONFLICT DO NOTHING;

-- ============================================================================
-- STARLOG PRODUCTION COMPATIBILITY / HARDENING PATCH
-- This section reconciles the live frontend with the schema above.
-- Referral reward intentionally remains NGN 1,000.
-- ============================================================================

-- Orders support both marketplace-template orders and new custom-design orders.
ALTER TABLE public.orders
  ALTER COLUMN template_id DROP NOT NULL;

ALTER TABLE public.orders
  ADD COLUMN IF NOT EXISTS is_custom BOOLEAN NOT NULL DEFAULT false,
  ADD COLUMN IF NOT EXISTS brief TEXT,
  ADD COLUMN IF NOT EXISTS category_id UUID REFERENCES public.categories(id) ON DELETE SET NULL,
  ADD COLUMN IF NOT EXISTS subcategory_id UUID REFERENCES public.subcategories(id) ON DELETE SET NULL;

UPDATE public.orders
SET is_custom = (template_id IS NULL)
WHERE is_custom IS DISTINCT FROM (template_id IS NULL);

ALTER TABLE public.orders
  ADD CONSTRAINT orders_custom_shape_chk
  CHECK ((is_custom = true AND template_id IS NULL) OR (is_custom = false AND template_id IS NOT NULL));

ALTER TABLE public.orders
  ADD CONSTRAINT orders_custom_level_chk
  CHECK (complexity_level IS NOT NULL);

-- Replace the old template-only pricing trigger so custom orders are priced
-- from their selected design level while template orders use the template.
DROP TRIGGER IF EXISTS trg_orders_price_insert ON public.orders;
CREATE OR REPLACE FUNCTION public.set_order_price_from_template()
RETURNS trigger LANGUAGE plpgsql SET search_path = public AS $$
DECLARE
  t_price numeric;
  t_level public.design_level;
  t_currency text;
BEGIN
  IF NEW.is_custom = true OR NEW.template_id IS NULL THEN
    IF NEW.complexity_level IS NULL THEN
      RAISE EXCEPTION 'Custom orders require a design level';
    END IF;
    NEW.template_id := NULL;
    NEW.is_custom := true;
    IF NOT public.level_allowed_for_product(NEW.category_id, NEW.subcategory_id, NEW.complexity_level) THEN
      RAISE EXCEPTION 'Selected design level is not available for this category';
    END IF;
    NEW.total_price := public.price_for_level(NEW.complexity_level);
    NEW.currency := 'NGN';
  ELSE
    NEW.is_custom := false;
    SELECT price, complexity_level, currency, category_id, subcategory_id INTO t_price, t_level, t_currency, NEW.category_id, NEW.subcategory_id
      FROM public.templates WHERE id = NEW.template_id;
    IF t_price IS NULL THEN
      RAISE EXCEPTION 'Unknown design %', NEW.template_id;
    END IF;
    IF NOT public.level_allowed_for_product(NEW.category_id, NEW.subcategory_id, t_level) THEN
      RAISE EXCEPTION 'Selected design level is not available for this category';
    END IF;
    NEW.total_price := t_price;
    NEW.complexity_level := t_level;
    NEW.currency := coalesce(t_currency, 'NGN');
  END IF;
  NEW.order_status := 'Pending';
  RETURN NEW;
END; $$;
CREATE TRIGGER trg_orders_price_insert
BEFORE INSERT ON public.orders
FOR EACH ROW EXECUTE FUNCTION public.set_order_price_from_template();

-- Existing freeze trigger now also protects the order type and category/level
-- fields that determine the purchased product.
CREATE OR REPLACE FUNCTION public.freeze_order_price()
RETURNS trigger LANGUAGE plpgsql SET search_path = public AS $$
BEGIN
  NEW.total_price := OLD.total_price;
  NEW.currency := OLD.currency;
  NEW.complexity_level := OLD.complexity_level;
  NEW.template_id := OLD.template_id;
  NEW.is_custom := OLD.is_custom;
  NEW.category_id := OLD.category_id;
  NEW.subcategory_id := OLD.subcategory_id;
  NEW.brief := OLD.brief;
  RETURN NEW;
END; $$;

-- Re-customization requests: maximum of three per order, owned by customer,
-- with admin control for processing.
CREATE TABLE IF NOT EXISTS public.recustomization_requests (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  order_id UUID NOT NULL REFERENCES public.orders(id) ON DELETE CASCADE,
  user_id UUID NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  message TEXT NOT NULL CHECK (length(trim(message)) > 0),
  status public.request_status NOT NULL DEFAULT 'Pending',
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_recustomization_order ON public.recustomization_requests(order_id, created_at);
CREATE INDEX IF NOT EXISTS idx_recustomization_user ON public.recustomization_requests(user_id, created_at);
ALTER TABLE public.recustomization_requests ENABLE ROW LEVEL SECURITY;
GRANT SELECT, INSERT ON public.recustomization_requests TO authenticated;
GRANT UPDATE ON public.recustomization_requests TO authenticated;
GRANT ALL ON public.recustomization_requests TO service_role;
DROP POLICY IF EXISTS recustom_select_own ON public.recustomization_requests;
DROP POLICY IF EXISTS recustom_insert_own ON public.recustomization_requests;
DROP POLICY IF EXISTS recustom_admin_update ON public.recustomization_requests;
CREATE POLICY recustom_select_own ON public.recustomization_requests FOR SELECT TO authenticated
  USING (user_id = auth.uid() OR public.is_admin(auth.uid()));
CREATE POLICY recustom_insert_own ON public.recustomization_requests FOR INSERT TO authenticated
  WITH CHECK (
    user_id = auth.uid()
    AND EXISTS (
      SELECT 1 FROM public.orders o
      WHERE o.id = order_id AND o.user_id = auth.uid() AND o.order_status IN ('Paid','In Progress','Completed')
    )
    AND (SELECT count(*) FROM public.recustomization_requests r WHERE r.order_id = order_id) < 3
  );
CREATE POLICY recustom_admin_update ON public.recustomization_requests FOR UPDATE TO authenticated
  USING (public.is_admin(auth.uid())) WITH CHECK (public.is_admin(auth.uid()));
DROP TRIGGER IF EXISTS trg_recustomization_updated ON public.recustomization_requests;
CREATE TRIGGER trg_recustomization_updated BEFORE UPDATE ON public.recustomization_requests
FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

-- Payout requests replace the old practice of storing payout requests as
-- contact messages. Pending/processing/paid requests reserve the balance so
-- users cannot submit the same referral earnings repeatedly.
DO $$ BEGIN CREATE TYPE public.payout_status AS ENUM ('Pending','Processing','Paid','Rejected','Cancelled'); EXCEPTION WHEN duplicate_object THEN NULL; END $$;
CREATE TABLE IF NOT EXISTS public.payout_requests (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id UUID NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  amount NUMERIC(12,2) NOT NULL CHECK (amount > 0),
  bank_name TEXT NOT NULL CHECK (length(trim(bank_name)) > 0),
  account_number TEXT NOT NULL CHECK (account_number ~ '^[0-9]{10}$'),
  account_name TEXT NOT NULL CHECK (length(trim(account_name)) >= 3),
  status public.payout_status NOT NULL DEFAULT 'Pending',
  admin_note TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  processed_at TIMESTAMPTZ
);
CREATE INDEX IF NOT EXISTS idx_payout_user_status ON public.payout_requests(user_id, status, created_at DESC);
ALTER TABLE public.payout_requests ENABLE ROW LEVEL SECURITY;
GRANT SELECT, INSERT ON public.payout_requests TO authenticated;
GRANT UPDATE ON public.payout_requests TO authenticated;
GRANT ALL ON public.payout_requests TO service_role;
DROP POLICY IF EXISTS payout_select_own ON public.payout_requests;
DROP POLICY IF EXISTS payout_insert_own ON public.payout_requests;
DROP POLICY IF EXISTS payout_admin_update ON public.payout_requests;
CREATE POLICY payout_select_own ON public.payout_requests FOR SELECT TO authenticated
  USING (user_id = auth.uid() OR public.is_admin(auth.uid()));
-- Available referral balance = credited rewards minus any payout requests that
-- are pending, processing or already paid.
CREATE OR REPLACE FUNCTION public.available_referral_balance(_user_id UUID)
RETURNS NUMERIC LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT greatest(
    0::numeric,
    coalesce((SELECT sum(reward_amount) FROM public.referrals
              WHERE referrer_user_id = _user_id AND reward_status = 'Credited'), 0)
    - coalesce((SELECT sum(amount) FROM public.payout_requests
                WHERE user_id = _user_id AND status IN ('Pending','Processing','Paid')), 0)
  );
$$;
REVOKE ALL ON FUNCTION public.available_referral_balance(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.available_referral_balance(UUID) TO authenticated;


CREATE OR REPLACE FUNCTION public.validate_payout_request()
RETURNS trigger LANGUAGE plpgsql SET search_path = public AS $$
BEGIN
  IF auth.uid() IS NOT NULL AND NEW.user_id <> auth.uid() AND NOT public.is_admin(auth.uid()) THEN
    RAISE EXCEPTION 'Invalid payout owner';
  END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(NEW.user_id::text, 0));
  IF NEW.amount > public.available_referral_balance(NEW.user_id) THEN
    RAISE EXCEPTION 'Requested amount exceeds available referral balance';
  END IF;
  RETURN NEW;
END; $$;
DROP TRIGGER IF EXISTS trg_validate_payout ON public.payout_requests;
CREATE TRIGGER trg_validate_payout BEFORE INSERT ON public.payout_requests
FOR EACH ROW EXECUTE FUNCTION public.validate_payout_request();

CREATE POLICY payout_insert_own ON public.payout_requests FOR INSERT TO authenticated
  WITH CHECK (
    user_id = auth.uid()
    AND amount <= public.available_referral_balance(auth.uid())
  );
CREATE POLICY payout_admin_update ON public.payout_requests FOR UPDATE TO authenticated
  USING (public.is_admin(auth.uid())) WITH CHECK (public.is_admin(auth.uid()));

-- Enforce the three-request limit at trigger level as well as RLS, avoiding
-- concurrent inserts bypassing the count check.
CREATE OR REPLACE FUNCTION public.enforce_recustomization_limit()
RETURNS trigger LANGUAGE plpgsql SET search_path = public AS $$
DECLARE n integer; owner_id uuid;
BEGIN
  SELECT user_id INTO owner_id FROM public.orders WHERE id = NEW.order_id;
  IF owner_id IS NULL OR owner_id <> NEW.user_id THEN
    RAISE EXCEPTION 'Invalid order owner';
  END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(NEW.order_id::text, 0));
  SELECT count(*) INTO n FROM public.recustomization_requests WHERE order_id = NEW.order_id;
  IF n >= 3 THEN RAISE EXCEPTION 'Maximum of 3 re-customization requests reached'; END IF;
  RETURN NEW;
END; $$;
DROP TRIGGER IF EXISTS trg_recustomization_limit ON public.recustomization_requests;
CREATE TRIGGER trg_recustomization_limit BEFORE INSERT ON public.recustomization_requests
FOR EACH ROW EXECUTE FUNCTION public.enforce_recustomization_limit();

-- Payment submissions can be created by the owner as Pending only. The
-- backend/service role or an authorized admin is responsible for changing the
-- status to Successful after actual verification.
GRANT INSERT ON public.payments TO authenticated;
CREATE OR REPLACE FUNCTION public.prepare_payment_insert()
RETURNS trigger LANGUAGE plpgsql SET search_path = public AS $$
DECLARE expected numeric; order_user uuid; order_currency text;
BEGIN
  SELECT total_price, user_id, currency INTO expected, order_user, order_currency
  FROM public.orders WHERE id = NEW.order_id;
  IF expected IS NULL THEN RAISE EXCEPTION 'Order not found'; END IF;
  IF order_user <> NEW.user_id OR (auth.uid() IS NOT NULL AND NEW.user_id <> auth.uid()) THEN RAISE EXCEPTION 'Invalid payment owner'; END IF;
  IF NEW.amount <> expected THEN RAISE EXCEPTION 'Payment amount must equal the order total'; END IF;
  NEW.amount := expected;
  NEW.currency := coalesce(order_currency, 'NGN');
  NEW.payment_status := 'Pending';
  NEW.payment_date := NULL;
  RETURN NEW;
END; $$;
DROP TRIGGER IF EXISTS trg_prepare_payment_insert ON public.payments;
CREATE TRIGGER trg_prepare_payment_insert BEFORE INSERT ON public.payments
FOR EACH ROW EXECUTE FUNCTION public.prepare_payment_insert();
DROP POLICY IF EXISTS payments_insert_own ON public.payments;
CREATE POLICY payments_insert_own ON public.payments FOR INSERT TO authenticated
  WITH CHECK (user_id = auth.uid());

-- Admins may verify payments from an admin dashboard; ordinary users cannot
-- update payment status.
GRANT UPDATE ON public.payments TO authenticated;
DROP POLICY IF EXISTS payments_admin_update ON public.payments;
CREATE POLICY payments_admin_update ON public.payments FOR UPDATE TO authenticated
  USING (public.is_admin(auth.uid())) WITH CHECK (public.is_admin(auth.uid()));

-- Keep the requested referral amount at NGN 1,000.
INSERT INTO public.app_settings (key, value, description, is_public)
VALUES ('referral_reward_amount','1000','Reward per verified referral (NGN)',true)
ON CONFLICT (key) DO UPDATE SET value = '1000', description = EXCLUDED.description;

-- Harden profile self-updates: users should not be able to change referral
-- attribution or identity fields directly from the browser.
REVOKE UPDATE ON public.profiles FROM authenticated;
GRANT UPDATE (full_name, phone, profile_picture) ON public.profiles TO authenticated;

-- The frontend reads these public settings for payment instructions and the
-- referral programme.
INSERT INTO public.app_settings (key, value, description, is_public)
VALUES
 ('payment_provider','paystack','Payment provider',true),
 ('referral_reward_amount','1000','Current reward per successful referral (NGN)',true)
ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value, description = EXCLUDED.description, is_public = true;

-- Useful indexes for the admin and customer dashboard.
CREATE INDEX IF NOT EXISTS idx_orders_custom ON public.orders(is_custom, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_orders_category ON public.orders(category_id);
CREATE INDEX IF NOT EXISTS idx_payments_reference_status ON public.payments(transaction_reference, payment_status);

/* ========================================================================
   STARLOG AUTHENTICATION SETUP NOTE
   ========================================================================
   PostgreSQL cannot configure the hosted authentication email/SMS templates.
   In Supabase Authentication > Email Templates, use {{ .Token }} for the
   Confirm signup and Reset Password templates instead of a confirmation URL.
   For OTP SMS messages, use {{ .Code }}. Keep those messages branded as
   Starlog and use a sender/SMTP service controlled by the Starlog operator.
   The frontend verifies six-digit codes for signup, login and recovery.
   See SUPABASE_AUTH_SETUP.txt included with the backend package for the exact
   template text and settings checklist.
*/

-- ============================================================================
-- STARLOG ADMIN CATALOGUE / HOT PICKS MANAGEMENT PATCH
-- ============================================================================
-- Backend-controlled authority:
-- Set STARLOG_ADMIN_EMAILS in the backend environment to one or more exact
-- Starlog account emails. The backend will create the corresponding public.admins
-- row when that account authenticates. Do not grant admin from frontend code.

-- Storage buckets used by the admin catalogue. If they already exist, leave them.
INSERT INTO storage.buckets (id, name, public)
VALUES
  ('design-previews','design-previews',true),
  ('original-design-files','original-design-files',false)
ON CONFLICT (id) DO UPDATE SET public = EXCLUDED.public;

-- Re-state catalogue storage policies idempotently.
DROP POLICY IF EXISTS "design_previews_read" ON storage.objects;
DROP POLICY IF EXISTS "design_previews_admin_write" ON storage.objects;
DROP POLICY IF EXISTS "original_files_admin_only" ON storage.objects;

CREATE POLICY "design_previews_read" ON storage.objects
FOR SELECT TO anon, authenticated
USING (bucket_id = 'design-previews');

CREATE POLICY "design_previews_admin_write" ON storage.objects
FOR ALL TO authenticated
USING (bucket_id = 'design-previews' AND public.is_admin(auth.uid()))
WITH CHECK (bucket_id = 'design-previews' AND public.is_admin(auth.uid()));

CREATE POLICY "original_files_admin_only" ON storage.objects
FOR ALL TO authenticated
USING (bucket_id = 'original-design-files' AND public.is_admin(auth.uid()))
WITH CHECK (bucket_id = 'original-design-files' AND public.is_admin(auth.uid()));

-- Hot Pick storage uses design-previews and is therefore publicly readable,
-- while browser writes are restricted to admins by the policy above.
CREATE INDEX IF NOT EXISTS idx_templates_admin_created ON public.templates(created_at DESC);
CREATE INDEX IF NOT EXISTS idx_templates_admin_active ON public.templates(is_active, created_at DESC);

-- Keep Hot Pick management safe and deterministic.
DROP POLICY IF EXISTS "hot_picks_public_read" ON public.hot_picks;
DROP POLICY IF EXISTS "hot_picks_admin_manage" ON public.hot_picks;
CREATE POLICY "hot_picks_public_read" ON public.hot_picks
FOR SELECT TO anon, authenticated USING (is_active = true);
CREATE POLICY "hot_picks_admin_manage" ON public.hot_picks
FOR ALL TO authenticated
USING (public.is_admin(auth.uid()))
WITH CHECK (public.is_admin(auth.uid()));

-- A design is normally deactivated instead of deleted so existing orders keep
-- their template reference. Existing orders remain tied to the same design.
COMMENT ON TABLE public.templates IS
'Starlog marketplace designs. Admin backend controls creation, replacement and activation status.';
COMMENT ON TABLE public.hot_picks IS
'Starlog homepage Hot Pick slots 1-10. Admin backend controls images, linked designs and visibility.';


-- ============ affiliate links with multiple searchable terms ============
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
DROP TRIGGER IF EXISTS trg_affiliate_links_updated ON public.affiliate_links;
CREATE TRIGGER trg_affiliate_links_updated BEFORE UPDATE ON public.affiliate_links FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();
ALTER TABLE public.affiliate_links ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS affiliate_links_admin_only ON public.affiliate_links;
CREATE POLICY affiliate_links_admin_only ON public.affiliate_links FOR ALL TO authenticated USING (EXISTS (SELECT 1 FROM public.admins a WHERE a.user_id = auth.uid())) WITH CHECK (EXISTS (SELECT 1 FROM public.admins a WHERE a.user_id = auth.uid()));
GRANT ALL ON public.affiliate_links TO service_role;
