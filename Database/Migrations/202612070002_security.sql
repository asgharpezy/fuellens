CREATE FUNCTION public.fuellens_approved() RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
    SELECT EXISTS (
        SELECT 1
        FROM auth.users a
        JOIN public.approved_users u ON u.email = lower(a.email)
        WHERE a.id = auth.uid() AND a.email_confirmed_at IS NOT NULL
          AND a.raw_app_meta_data->>'provider' = 'google' AND u.is_active
    );
$$;

REVOKE EXECUTE ON FUNCTION public.fuellens_approved() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.fuellens_approved() TO authenticated;

ALTER TABLE public.profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.approved_users ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.vehicles ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.odometer_logs ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.fuel_entries ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.user_settings ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON public.profiles, public.approved_users, public.vehicles, public.odometer_logs, public.fuel_entries, public.user_settings
    FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.profiles, public.vehicles, public.odometer_logs, public.fuel_entries, public.user_settings TO authenticated;

CREATE POLICY own_profile ON public.profiles FOR SELECT TO authenticated
    USING ((SELECT auth.uid()) = id AND (SELECT public.fuellens_approved()));
CREATE POLICY own_vehicles ON public.vehicles FOR SELECT TO authenticated
    USING ((SELECT auth.uid()) = user_id AND (SELECT public.fuellens_approved()));
CREATE POLICY own_odometer_logs ON public.odometer_logs FOR SELECT TO authenticated
    USING ((SELECT auth.uid()) = user_id AND (SELECT public.fuellens_approved()));
CREATE POLICY own_fuel_entries ON public.fuel_entries FOR SELECT TO authenticated
    USING ((SELECT auth.uid()) = user_id AND (SELECT public.fuellens_approved()));
CREATE POLICY own_settings ON public.user_settings FOR SELECT TO authenticated
    USING ((SELECT auth.uid()) = user_id AND (SELECT public.fuellens_approved()));

INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES ('fuellens-photos', 'fuellens-photos', false, 2097152, ARRAY['image/jpeg'])
ON CONFLICT (id) DO UPDATE SET public = false, file_size_limit = excluded.file_size_limit,
    allowed_mime_types = excluded.allowed_mime_types;

CREATE POLICY fuellens_photo_select ON storage.objects FOR SELECT TO authenticated
    USING (bucket_id = 'fuellens-photos' AND (SELECT public.fuellens_approved())
        AND name ~ ('^' || (SELECT auth.uid()) || '/(vehicle-[0-9a-f-]{36}|[0-9a-f-]{36}-(odometer|receipt))[.]jpg$'));
CREATE POLICY fuellens_photo_insert ON storage.objects FOR INSERT TO authenticated
    WITH CHECK (bucket_id = 'fuellens-photos' AND (SELECT public.fuellens_approved())
        AND name ~ ('^' || (SELECT auth.uid()) || '/(vehicle-[0-9a-f-]{36}|[0-9a-f-]{36}-(odometer|receipt))[.]jpg$'));
CREATE POLICY fuellens_photo_update ON storage.objects FOR UPDATE TO authenticated
    USING (bucket_id = 'fuellens-photos' AND (SELECT public.fuellens_approved())
        AND name ~ ('^' || (SELECT auth.uid()) || '/(vehicle-[0-9a-f-]{36}|[0-9a-f-]{36}-(odometer|receipt))[.]jpg$'))
    WITH CHECK (bucket_id = 'fuellens-photos' AND (SELECT public.fuellens_approved())
        AND name ~ ('^' || (SELECT auth.uid()) || '/(vehicle-[0-9a-f-]{36}|[0-9a-f-]{36}-(odometer|receipt))[.]jpg$'));
CREATE POLICY fuellens_photo_delete ON storage.objects FOR DELETE TO authenticated
    USING (bucket_id = 'fuellens-photos' AND (SELECT public.fuellens_approved())
        AND name ~ ('^' || (SELECT auth.uid()) || '/(vehicle-[0-9a-f-]{36}|[0-9a-f-]{36}-(odometer|receipt))[.]jpg$'));

CREATE FUNCTION public.access_profile() RETURNS jsonb
LANGUAGE sql STABLE SECURITY INVOKER SET search_path = '' AS $$
    SELECT jsonb_build_object('id', p.id, 'full_name', p.full_name, 'email', p.email, 'avatar_url', p.avatar_url)
    FROM public.profiles p WHERE p.id = (SELECT auth.uid());
$$;

CREATE FUNCTION public.read_snapshot() RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY INVOKER SET search_path = '' AS $$
BEGIN
    IF NOT public.fuellens_approved() THEN
        RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'This account has not been approved.';
    END IF;
    RETURN jsonb_build_object(
        'vehicles', coalesce((SELECT jsonb_agg(to_jsonb(v) ORDER BY v.created_at) FROM public.vehicles v), '[]'::jsonb),
        'odometer_logs', coalesce((SELECT jsonb_agg(to_jsonb(o) ORDER BY o.reading_date) FROM public.odometer_logs o), '[]'::jsonb),
        'fuel_entries', coalesce((SELECT jsonb_agg(to_jsonb(f) ORDER BY f.transaction_date) FROM public.fuel_entries f), '[]'::jsonb),
        'settings', coalesce((SELECT to_jsonb(s) FROM public.user_settings s WHERE s.user_id = (SELECT auth.uid())), '{}'::jsonb)
    );
END;
$$;

REVOKE EXECUTE ON FUNCTION public.access_profile(), public.read_snapshot() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.access_profile(), public.read_snapshot() TO authenticated;
