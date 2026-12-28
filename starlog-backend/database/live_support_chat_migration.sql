-- Persistent customer/admin chat. Additive migration; does not alter legacy contact_messages.
CREATE TABLE IF NOT EXISTS public.support_conversations (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  customer_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  subject TEXT NOT NULL DEFAULT 'Customer support',
  status TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open','closed')),
  assigned_admin_user_id UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  last_message_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS support_conversations_customer_idx ON public.support_conversations(customer_id,last_message_at DESC);
CREATE INDEX IF NOT EXISTS support_conversations_recent_idx ON public.support_conversations(last_message_at DESC);
CREATE TABLE IF NOT EXISTS public.support_chat_messages (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  conversation_id UUID NOT NULL REFERENCES public.support_conversations(id) ON DELETE CASCADE,
  sender_user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  sender_type TEXT NOT NULL CHECK (sender_type IN ('customer','admin')),
  message TEXT NOT NULL CHECK (char_length(message) BETWEEN 1 AND 5000),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS support_chat_messages_conversation_idx ON public.support_chat_messages(conversation_id,created_at);
ALTER TABLE public.support_conversations ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.support_chat_messages ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.support_conversations, public.support_chat_messages FROM anon, authenticated;
GRANT ALL ON public.support_conversations, public.support_chat_messages TO service_role;
-- All access is mediated by FastAPI after Supabase JWT and role/ownership checks.
