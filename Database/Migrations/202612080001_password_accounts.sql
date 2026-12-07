CREATE TABLE public.approved_accounts (
    user_id uuid PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
    username text NOT NULL UNIQUE CHECK (username ~ '^[a-z0-9][a-z0-9_-]{2,23}$'),
    is_active boolean NOT NULL DEFAULT true,
    approved_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE public.approved_accounts ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.approved_accounts FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.fuellens_approved() RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
    SELECT EXISTS (
        SELECT 1
        FROM auth.users a
        JOIN public.approved_accounts approved ON approved.user_id = a.id
        WHERE a.id = auth.uid() AND a.email_confirmed_at IS NOT NULL
          AND a.raw_app_meta_data->>'provider' = 'email'
          AND lower(a.email) = approved.username || '@users.fuellens.invalid'
          AND approved.is_active
    );
$$;

-- Existing policies reference the replaced approval function. Keep previous
-- profile rows and approvals intact for installations that need to migrate users.
CREATE OR REPLACE FUNCTION public.access_profile() RETURNS jsonb
LANGUAGE sql STABLE SECURITY INVOKER SET search_path = '' AS $$
    SELECT jsonb_build_object(
        'id', p.id,
        'full_name', split_part(p.email, '@', 1),
        'username', split_part(p.email, '@', 1)
    )
    FROM public.profiles p WHERE p.id = (SELECT auth.uid());
$$;
