CREATE TABLE public.oil_changes (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id uuid NOT NULL,
    vehicle_id uuid NOT NULL,
    changed_on date NOT NULL CHECK (isfinite(changed_on)),
    oil_change_km numeric(12,2) NOT NULL CHECK (oil_change_km >= 0 AND oil_change_km <> 'NaN'::numeric),
    observed_odometer_km numeric(12,2) CHECK (observed_odometer_km >= 0 AND observed_odometer_km <> 'NaN'::numeric),
    notes text CHECK (length(notes) <= 1000),
    created_at timestamptz NOT NULL DEFAULT now(),
    updated_at timestamptz NOT NULL DEFAULT now(),
    FOREIGN KEY (user_id, vehicle_id) REFERENCES public.vehicles(user_id, id) ON DELETE CASCADE,
    UNIQUE (vehicle_id, changed_on, oil_change_km)
);

CREATE INDEX oil_changes_by_owner ON public.oil_changes(user_id, changed_on DESC);
CREATE TRIGGER oil_changes_updated BEFORE UPDATE ON public.oil_changes
    FOR EACH ROW EXECUTE FUNCTION fuellens_private.set_updated_at();

ALTER TABLE public.oil_changes ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.oil_changes FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.oil_changes TO authenticated;

CREATE POLICY own_oil_changes ON public.oil_changes FOR SELECT TO authenticated
    USING ((SELECT auth.uid()) = user_id AND (SELECT public.fuellens_approved()));

CREATE FUNCTION public.save_oil_change(p_oil_change jsonb) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
    owner_id uuid := fuellens_private.lock_account();
    item public.oil_changes := jsonb_populate_record(NULL::public.oil_changes, p_oil_change);
    existing public.oil_changes;
    local_zone text;
    vehicle_active boolean;
BEGIN
    IF item.id IS NULL THEN RAISE EXCEPTION 'Oil change ID is required.'; END IF;

    SELECT is_active INTO vehicle_active FROM public.vehicles WHERE id = item.vehicle_id AND user_id = owner_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Choose a vehicle you own.'; END IF;

    SELECT timezone INTO local_zone FROM public.user_settings WHERE user_id = owner_id;
    IF item.changed_on > (statement_timestamp() AT TIME ZONE coalesce(local_zone, 'Asia/Kolkata'))::date THEN
        RAISE EXCEPTION 'Choose an oil change date on or before today.';
    END IF;

    item.notes := nullif(btrim(item.notes), '');
    SELECT * INTO existing FROM public.oil_changes WHERE id = item.id AND user_id = owner_id;
    IF FOUND THEN
        IF existing.vehicle_id <> item.vehicle_id THEN
            RAISE EXCEPTION 'An oil change cannot be moved to another vehicle.';
        END IF;
        IF item.updated_at IS NULL AND ROW(existing.changed_on, existing.oil_change_km, existing.observed_odometer_km, existing.notes)
            IS NOT DISTINCT FROM ROW(item.changed_on, item.oil_change_km, item.observed_odometer_km, item.notes) THEN
            RETURN;
        END IF;
        IF item.updated_at IS DISTINCT FROM existing.updated_at THEN
            RAISE EXCEPTION 'This oil change was edited elsewhere. Reload and try again.';
        END IF;
        UPDATE public.oil_changes SET changed_on = item.changed_on, oil_change_km = item.oil_change_km,
            observed_odometer_km = item.observed_odometer_km, notes = item.notes WHERE id = item.id AND user_id = owner_id;
    ELSE
        IF item.updated_at IS NOT NULL THEN RAISE EXCEPTION 'This oil change no longer exists.'; END IF;
        IF NOT vehicle_active THEN RAISE EXCEPTION 'Choose an active vehicle to log an oil change.'; END IF;

        INSERT INTO public.oil_changes (id, user_id, vehicle_id, changed_on, oil_change_km, observed_odometer_km, notes)
        VALUES (item.id, owner_id, item.vehicle_id, item.changed_on, item.oil_change_km, item.observed_odometer_km, item.notes);
    END IF;
EXCEPTION WHEN unique_violation THEN
    RAISE EXCEPTION 'An oil change already exists at this date and kilometre, or the entry ID is unavailable.';
END;
$$;

CREATE FUNCTION public.delete_oil_change(p_id uuid, p_version timestamptz) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE owner_id uuid := fuellens_private.lock_account();
BEGIN
    DELETE FROM public.oil_changes WHERE user_id = owner_id AND id = p_id AND updated_at = p_version;
    IF NOT FOUND THEN RAISE EXCEPTION 'This oil change changed or was removed. Reload before retrying.'; END IF;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.save_oil_change(jsonb), public.delete_oil_change(uuid,timestamptz) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.save_oil_change(jsonb), public.delete_oil_change(uuid,timestamptz) TO authenticated;

CREATE OR REPLACE FUNCTION public.read_snapshot() RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY INVOKER SET search_path = '' AS $$
BEGIN
    IF NOT public.fuellens_approved() THEN
        RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'This account has not been approved.';
    END IF;
    RETURN jsonb_build_object(
        'vehicles', coalesce((SELECT jsonb_agg(to_jsonb(v) ORDER BY v.created_at) FROM public.vehicles v), '[]'::jsonb),
        'odometer_logs', coalesce((SELECT jsonb_agg(to_jsonb(o) ORDER BY o.reading_date) FROM public.odometer_logs o), '[]'::jsonb),
        'fuel_entries', coalesce((SELECT jsonb_agg(to_jsonb(f) ORDER BY f.transaction_date) FROM public.fuel_entries f), '[]'::jsonb),
        'oil_changes', coalesce((SELECT jsonb_agg(to_jsonb(c) ORDER BY c.changed_on DESC, c.oil_change_km DESC) FROM public.oil_changes c), '[]'::jsonb),
        'settings', coalesce((SELECT to_jsonb(s) FROM public.user_settings s WHERE s.user_id = (SELECT auth.uid())), '{}'::jsonb)
    );
END;
$$;
