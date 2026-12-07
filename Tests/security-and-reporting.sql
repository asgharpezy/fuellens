INSERT INTO auth.users (id,email,email_confirmed_at,raw_app_meta_data,raw_user_meta_data) VALUES
('00000000-0000-0000-0000-000000000001','first@users.fuellens.invalid',now(),'{"provider":"email"}','{"full_name":"Untrusted metadata"}'),
('00000000-0000-0000-0000-000000000002','second@users.fuellens.invalid',now(),'{"provider":"email"}','{}');
INSERT INTO public.approved_accounts (user_id, username) VALUES ('00000000-0000-0000-0000-000000000001', 'first');

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000002', true);
DO $$
BEGIN
    IF public.fuellens_approved() OR public.access_profile() IS NOT NULL THEN
        RAISE EXCEPTION 'Registration granted access before approval';
    END IF;
    BEGIN
        INSERT INTO public.approved_accounts (user_id, username) VALUES (auth.uid(), 'second');
        RAISE EXCEPTION 'Self-approval succeeded';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END;
$$;
RESET ROLE;
INSERT INTO public.approved_accounts (user_id, username) VALUES ('00000000-0000-0000-0000-000000000002', 'second');

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000001', true);
DO $$
DECLARE
    car uuid := '00000000-0000-0000-0000-000000000101';
    log1 uuid := '00000000-0000-0000-0000-000000000201';
    log2 uuid := '00000000-0000-0000-0000-000000000202';
    log3 uuid := '00000000-0000-0000-0000-000000000203';
    f1 uuid := '00000000-0000-0000-0000-000000000301';
    f2 uuid := '00000000-0000-0000-0000-000000000302';
    f3 uuid := '00000000-0000-0000-0000-000000000303';
    payload jsonb;
    refill jsonb;
    version timestamptz;
    report jsonb;
    service_id uuid := '00000000-0000-0000-0000-000000000401';
    service_payload jsonb;
    service_version timestamptz;
BEGIN
    IF public.access_profile()->>'username' IS DISTINCT FROM 'first' THEN RAISE EXCEPTION 'Profile trigger failed'; END IF;
    PERFORM public.save_vehicle(jsonb_build_object('id',car,'vehicle_name','Car','vehicle_type','Car',
        'manufacturer','Honda','model','City','fuel_type','Petrol','initial_odometer',900,'is_active',true,'is_default',true,'expected_mileage',16));
    payload := jsonb_build_object('id',log1,'vehicle_id',car,'reading_date','2026-12-01T02:00:00Z','odometer_reading',1000,
        'reading_type','Reading','is_manually_corrected',false);
    refill := jsonb_build_object('id',f1,'vehicle_id',car,'transaction_date','2026-12-01T02:00:00Z','odometer_log_id',log1,
        'amount',3000,'price_per_litre',100,'fuel_quantity',30,'is_full_tank',true);
    PERFORM public.save_entry(log1,payload,refill);
    PERFORM public.save_entry(log1,payload,refill);
    IF (SELECT count(*) FROM public.odometer_logs) <> 1 THEN RAISE EXCEPTION 'Idempotency failed'; END IF;

    PERFORM public.save_entry(log3,payload || jsonb_build_object('id',log3,'reading_date','2026-12-03T03:00:00Z','odometer_reading',1300),
        refill || jsonb_build_object('id',f3,'odometer_log_id',log3,'transaction_date','2026-12-03T03:00:00Z','amount',1600,'fuel_quantity',16));
    PERFORM public.save_entry(log2,payload || jsonb_build_object('id',log2,'reading_date','2026-12-01T07:00:00Z','odometer_reading',1060),
        refill || jsonb_build_object('id',f2,'odometer_log_id',log2,'transaction_date','2026-12-01T07:00:00Z','amount',400,'fuel_quantity',4,'is_full_tank',false));
    IF (SELECT km_per_litre FROM public.full_tank_mileage(car)) IS DISTINCT FROM 15::numeric THEN RAISE EXCEPTION 'Full tank calculation failed'; END IF;
    report := public.dashboard_summary(car, '2026-12-01', '2026-12-01');
    IF (report->>'distance')::numeric IS DISTINCT FROM 60::numeric OR (report->>'expense')::numeric IS DISTINCT FROM 3400::numeric THEN
        RAISE EXCEPTION 'Daily report misattributed a cross-day distance: %', report;
    END IF;

    BEGIN
        PERFORM public.save_entry(gen_random_uuid(), payload || jsonb_build_object('id',gen_random_uuid(),
            'reading_date','2026-12-02T06:00:00Z','odometer_reading',1050), NULL);
        RAISE EXCEPTION 'Nonmonotonic backdated reading was accepted';
    EXCEPTION WHEN check_violation THEN NULL; END;
    BEGIN
        PERFORM public.save_entry(gen_random_uuid(),payload || jsonb_build_object('id',gen_random_uuid()),NULL);
        RAISE EXCEPTION 'Duplicate timestamp was accepted';
    EXCEPTION WHEN raise_exception THEN
        IF SQLERRM <> 'An odometer reading already exists for this vehicle at that time.' THEN RAISE; END IF;
    END;

    SELECT updated_at INTO version FROM public.odometer_logs WHERE id = log2;
    PERFORM public.save_entry(gen_random_uuid(),
        payload || jsonb_build_object('id',log2,'reading_date','2026-12-01T07:00:00Z','odometer_reading',1070,'updated_at',version),
        refill || jsonb_build_object('id',f2,'odometer_log_id',log2,'transaction_date','2026-12-01T07:00:00Z','amount',400,'fuel_quantity',4,
            'is_full_tank',false,'updated_at',(SELECT updated_at FROM public.fuel_entries WHERE id=f2)));
    BEGIN
        PERFORM public.delete_entry(log2,version);
        RAISE EXCEPTION 'A stale edit was deleted';
    EXCEPTION WHEN raise_exception THEN
        IF SQLERRM <> 'This entry changed or was removed. Reload before retrying.' THEN RAISE; END IF;
    END;
    PERFORM public.delete_entry(log2,(SELECT updated_at FROM public.odometer_logs WHERE id = log2));
    IF (SELECT km_per_litre FROM public.full_tank_mileage(car)) IS DISTINCT FROM 18.75::numeric THEN RAISE EXCEPTION 'Mileage failed to update after deletion'; END IF;
    service_payload := jsonb_build_object('id',service_id,'vehicle_id',car,'changed_on','2026-12-01',
        'oil_change_km',986.5,'observed_odometer_km',1081,'notes','Oil and filter');
    PERFORM public.save_oil_change(service_payload);
    PERFORM public.save_oil_change(service_payload);
    SELECT updated_at INTO service_version FROM public.oil_changes WHERE id = service_id;
    IF (SELECT count(*) FROM public.oil_changes) <> 1 OR NOT EXISTS (
        SELECT 1 FROM public.oil_changes WHERE id = service_id AND oil_change_km = 986.5 AND observed_odometer_km = 1081
    ) THEN RAISE EXCEPTION 'Oil change must store distinct readings and be safe to retry'; END IF;
    PERFORM public.save_oil_change(service_payload || jsonb_build_object('updated_at',service_version,'oil_change_km',988.25));
    IF (public.read_snapshot()->'oil_changes'->0->>'oil_change_km')::numeric IS DISTINCT FROM 988.25 THEN
        RAISE EXCEPTION 'Edited service did not reach the account snapshot';
    END IF;
    BEGIN
        PERFORM public.delete_oil_change(service_id,service_version);
        RAISE EXCEPTION 'A stale oil change edit was deleted';
    EXCEPTION WHEN raise_exception THEN
        IF SQLERRM <> 'This oil change changed or was removed. Reload before retrying.' THEN RAISE; END IF;
    END;
    PERFORM public.save_oil_change(service_payload || jsonb_build_object('id',gen_random_uuid(),'oil_change_km',988.5));
    PERFORM public.delete_oil_change((SELECT id FROM public.oil_changes WHERE oil_change_km = 988.5),
        (SELECT updated_at FROM public.oil_changes WHERE oil_change_km = 988.5));
    IF (SELECT count(*) FROM public.oil_changes) <> 1 THEN RAISE EXCEPTION 'Oil change deletion failed'; END IF;
    INSERT INTO storage.objects(bucket_id,name) VALUES ('fuellens-photos', '00000000-0000-0000-0000-000000000001/' || log1 || '-odometer.jpg');
END;
$$;

SELECT set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000002', true);
DO $$
BEGIN
    IF NOT public.fuellens_approved() OR public.access_profile()->>'username' IS DISTINCT FROM 'second' THEN RAISE EXCEPTION 'Second approved user missing'; END IF;
    IF EXISTS(SELECT 1 FROM public.vehicles) OR EXISTS(SELECT 1 FROM public.odometer_logs) OR
        EXISTS(SELECT 1 FROM public.fuel_entries) OR EXISTS(SELECT 1 FROM public.oil_changes) OR EXISTS(SELECT 1 FROM storage.objects) THEN
        RAISE EXCEPTION 'Second user can read the first user’s records';
    END IF;
    IF public.dashboard_summary('00000000-0000-0000-0000-000000000101','2026-12-01','2026-12-31') IS NOT NULL THEN
        RAISE EXCEPTION 'Reporting exposed the first user’s data';
    END IF;
    BEGIN
        PERFORM public.save_entry(gen_random_uuid(),
            '{"id":"00000000-0000-0000-0000-000000000999","vehicle_id":"00000000-0000-0000-0000-000000000101"}', NULL);
        RAISE EXCEPTION 'Cross-user vehicle write succeeded';
    EXCEPTION WHEN raise_exception THEN
        IF SQLERRM <> 'Choose a vehicle you own.' THEN RAISE; END IF;
    END;
    BEGIN
        PERFORM public.save_oil_change(
            '{"id":"00000000-0000-0000-0000-000000000401","vehicle_id":"00000000-0000-0000-0000-000000000101",
              "changed_on":"2026-12-01","oil_change_km":900,"observed_odometer_km":920}');
        RAISE EXCEPTION 'Cross-user oil change write succeeded';
    EXCEPTION WHEN raise_exception THEN
        IF SQLERRM <> 'Choose a vehicle you own.' THEN RAISE; END IF;
    END;
    BEGIN
        INSERT INTO storage.objects(bucket_id,name) VALUES ('fuellens-photos','00000000-0000-0000-0000-000000000001/00000000-0000-0000-0000-000000000210-odometer.jpg');
        RAISE EXCEPTION 'Cross-user photo upload succeeded';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    BEGIN
        UPDATE public.approved_accounts SET is_active = true;
        RAISE EXCEPTION 'An application user changed approvals';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    BEGIN
        INSERT INTO public.odometer_logs DEFAULT VALUES;
        RAISE EXCEPTION 'Direct write bypassed RPC';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END;
$$;

RESET ROLE;
UPDATE public.approved_accounts SET is_active = false WHERE username = 'first';
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000001', true);
DO $$
BEGIN
    IF public.fuellens_approved() OR public.access_profile() IS NOT NULL OR EXISTS(SELECT 1 FROM public.vehicles)
        OR EXISTS(SELECT 1 FROM storage.objects) THEN RAISE EXCEPTION 'Revoked user retains access'; END IF;
    BEGIN
        PERFORM public.read_snapshot();
        RAISE EXCEPTION 'Revoked user read a snapshot';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END;
$$;
