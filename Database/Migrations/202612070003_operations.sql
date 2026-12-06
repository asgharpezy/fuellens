CREATE FUNCTION fuellens_private.lock_account() RETURNS uuid
LANGUAGE plpgsql VOLATILE SECURITY INVOKER SET search_path = '' AS $$
DECLARE owner_id uuid := auth.uid();
BEGIN
    IF owner_id IS NULL OR NOT public.fuellens_approved() THEN
        RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'This account has not been approved.';
    END IF;
    PERFORM pg_advisory_xact_lock(hashtextextended(owner_id::text, 0));
    RETURN owner_id;
END;
$$;

CREATE FUNCTION fuellens_private.assert_odometer(owner_id uuid, vehicle uuid) RETURNS void
LANGUAGE plpgsql STABLE SECURITY INVOKER SET search_path = '' AS $$
BEGIN
    IF EXISTS (
        SELECT 1 FROM (
            SELECT l.odometer_reading, l.reading_type,
                lag(l.odometer_reading, 1, v.initial_odometer) OVER (ORDER BY l.reading_date) AS prior
            FROM public.odometer_logs l JOIN public.vehicles v ON (l.user_id, l.vehicle_id) = (v.user_id, v.id)
            WHERE l.user_id = owner_id AND l.vehicle_id = vehicle
        ) readings WHERE reading_type <> 'Replacement' AND odometer_reading < prior
    ) THEN
        RAISE EXCEPTION USING ERRCODE = '23514',
            MESSAGE = 'The odometer would go backwards. Check the readings before and after this entry, or log an odometer replacement.';
    END IF;
END;
$$;

CREATE FUNCTION public.save_vehicle(p_vehicle jsonb) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
    owner_id uuid := fuellens_private.lock_account();
    item public.vehicles := jsonb_populate_record(NULL::public.vehicles, p_vehicle);
    current_item public.vehicles;
BEGIN
    IF item.id IS NULL THEN RAISE EXCEPTION 'Vehicle ID is required.'; END IF;
    SELECT * INTO current_item FROM public.vehicles WHERE user_id = owner_id AND id = item.id;
    IF FOUND THEN
        IF item.updated_at IS DISTINCT FROM current_item.updated_at THEN
            RAISE EXCEPTION 'This vehicle changed elsewhere. Reload before retrying.';
        END IF;
        IF item.fuel_type <> current_item.fuel_type AND EXISTS (
            SELECT 1 FROM public.fuel_entries WHERE user_id = owner_id AND vehicle_id = item.id
        ) THEN
            RAISE EXCEPTION 'Fuel type cannot be changed for a vehicle with fuel history.';
        END IF;
    ELSIF item.updated_at IS NOT NULL THEN
        RAISE EXCEPTION 'This vehicle no longer exists.';
    END IF;

    IF item.is_default AND item.is_active THEN
        UPDATE public.vehicles SET is_default = false WHERE user_id = owner_id AND is_default AND id <> item.id;
    END IF;

    INSERT INTO public.vehicles (id, user_id, vehicle_name, vehicle_type, manufacturer, model, registration_number,
        fuel_type, tank_capacity, initial_odometer, expected_mileage, image_path, is_default, is_active)
    VALUES (item.id, owner_id, btrim(item.vehicle_name), item.vehicle_type, btrim(item.manufacturer), btrim(item.model),
        nullif(btrim(item.registration_number), ''), item.fuel_type, item.tank_capacity, item.initial_odometer,
        item.expected_mileage, item.image_path, item.is_default, item.is_active)
    ON CONFLICT (id) DO UPDATE SET vehicle_name = excluded.vehicle_name, vehicle_type = excluded.vehicle_type,
        manufacturer = excluded.manufacturer, model = excluded.model, registration_number = excluded.registration_number,
        fuel_type = excluded.fuel_type, tank_capacity = excluded.tank_capacity, initial_odometer = excluded.initial_odometer,
        expected_mileage = excluded.expected_mileage, image_path = excluded.image_path, is_default = excluded.is_default,
        is_active = excluded.is_active WHERE vehicles.user_id = owner_id;

    IF NOT FOUND THEN RAISE EXCEPTION 'Vehicle ID is unavailable.'; END IF;
    PERFORM fuellens_private.assert_odometer(owner_id, item.id);
    IF item.is_default THEN
        INSERT INTO public.user_settings(user_id, default_vehicle_id) VALUES (owner_id, item.id)
        ON CONFLICT (user_id) DO UPDATE SET default_vehicle_id = excluded.default_vehicle_id;
    ELSE
        UPDATE public.user_settings SET default_vehicle_id = NULL WHERE user_id = owner_id AND default_vehicle_id = item.id;
    END IF;
END;
$$;

CREATE FUNCTION public.save_settings(p_settings jsonb) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE owner_id uuid := fuellens_private.lock_account();
DECLARE item public.user_settings := jsonb_populate_record(NULL::public.user_settings, p_settings);
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_timezone_names WHERE name = item.timezone) THEN
        RAISE EXCEPTION 'Choose a valid report timezone.';
    END IF;
    IF item.default_vehicle_id IS NOT NULL AND NOT EXISTS (
        SELECT 1 FROM public.vehicles WHERE user_id = owner_id AND id = item.default_vehicle_id AND is_active
    ) THEN RAISE EXCEPTION 'Choose an active vehicle you own.'; END IF;

    UPDATE public.vehicles SET is_default = false
        WHERE user_id = owner_id AND is_default AND id IS DISTINCT FROM item.default_vehicle_id;
    UPDATE public.vehicles SET is_default = true WHERE user_id = owner_id AND id = item.default_vehicle_id AND NOT is_default;
    INSERT INTO public.user_settings (user_id, default_vehicle_id, currency, distance_unit, timezone, theme,
        reminder_enabled, reminder_time, retain_images)
    VALUES (owner_id, item.default_vehicle_id, item.currency, item.distance_unit, item.timezone, item.theme,
        item.reminder_enabled, item.reminder_time, item.retain_images)
    ON CONFLICT (user_id) DO UPDATE SET default_vehicle_id = excluded.default_vehicle_id, currency = excluded.currency,
        distance_unit = excluded.distance_unit, timezone = excluded.timezone, theme = excluded.theme,
        reminder_enabled = excluded.reminder_enabled, reminder_time = excluded.reminder_time, retain_images = excluded.retain_images;
END;
$$;

CREATE FUNCTION public.save_entry(p_operation uuid, p_log jsonb, p_fuel jsonb DEFAULT NULL) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
    owner_id uuid := fuellens_private.lock_account();
    log_item public.odometer_logs := jsonb_populate_record(NULL::public.odometer_logs, p_log);
    fuel_item public.fuel_entries;
    current_log public.odometer_logs;
    current_fuel public.fuel_entries;
    vehicle public.vehicles;
    content_hash text := md5(jsonb_build_array(p_log, p_fuel)::text);
    existing_hash text;
BEGIN
    IF p_operation IS NULL OR log_item.id IS NULL THEN RAISE EXCEPTION 'Operation and entry IDs are required.'; END IF;
    SELECT payload_hash INTO existing_hash FROM fuellens_private.operations WHERE user_id = owner_id AND operation_id = p_operation;
    IF FOUND THEN
        IF existing_hash <> content_hash THEN RAISE EXCEPTION 'This operation already saved a different entry. Reload before retrying.'; END IF;
        RETURN;
    END IF;

    SELECT * INTO vehicle FROM public.vehicles WHERE user_id = owner_id AND id = log_item.vehicle_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Choose a vehicle you own.'; END IF;
    SELECT * INTO current_log FROM public.odometer_logs WHERE user_id = owner_id AND id = log_item.id;
    IF FOUND THEN
        IF current_log.updated_at IS DISTINCT FROM log_item.updated_at OR current_log.vehicle_id <> log_item.vehicle_id THEN
            RAISE EXCEPTION 'This entry changed elsewhere. Reload before retrying.';
        END IF;
        SELECT * INTO current_fuel FROM public.fuel_entries WHERE user_id = owner_id AND odometer_log_id = log_item.id;
    ELSIF log_item.updated_at IS NOT NULL OR NOT vehicle.is_active THEN
        RAISE EXCEPTION 'The entry no longer exists or its vehicle is archived.';
    END IF;
    IF current_fuel.id IS NOT NULL AND (p_fuel IS NULL OR p_fuel = 'null'::jsonb) THEN
        RAISE EXCEPTION 'Edit this reading through its fuel entry.';
    END IF;
    IF EXISTS (SELECT 1 FROM public.odometer_logs WHERE user_id = owner_id AND vehicle_id = log_item.vehicle_id
        AND reading_date = log_item.reading_date AND id <> log_item.id) THEN
        RAISE EXCEPTION 'An odometer reading already exists for this vehicle at that time.';
    END IF;

    INSERT INTO public.odometer_logs (id, user_id, vehicle_id, reading_date, odometer_reading, reading_type, image_path,
        ocr_detected_value, ocr_confidence, is_manually_corrected, notes)
    VALUES (log_item.id, owner_id, log_item.vehicle_id, log_item.reading_date, log_item.odometer_reading,
        log_item.reading_type, log_item.image_path, log_item.ocr_detected_value, log_item.ocr_confidence,
        log_item.is_manually_corrected, log_item.notes)
    ON CONFLICT (id) DO UPDATE SET reading_date = excluded.reading_date, odometer_reading = excluded.odometer_reading,
        reading_type = excluded.reading_type, image_path = excluded.image_path, ocr_detected_value = excluded.ocr_detected_value,
        ocr_confidence = excluded.ocr_confidence, is_manually_corrected = excluded.is_manually_corrected, notes = excluded.notes
        WHERE odometer_logs.user_id = owner_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Entry ID is unavailable.'; END IF;

    IF p_fuel IS NOT NULL AND p_fuel <> 'null'::jsonb THEN
        fuel_item := jsonb_populate_record(NULL::public.fuel_entries, p_fuel);
        IF vehicle.fuel_type NOT IN ('Petrol', 'Diesel') OR log_item.reading_type = 'Replacement' THEN
            RAISE EXCEPTION 'Fuel purchases require a petrol or diesel vehicle and a regular odometer reading.';
        END IF;
        IF fuel_item.id IS NULL OR fuel_item.vehicle_id IS DISTINCT FROM log_item.vehicle_id
            OR fuel_item.odometer_log_id IS DISTINCT FROM log_item.id
            OR fuel_item.transaction_date IS DISTINCT FROM log_item.reading_date THEN
            RAISE EXCEPTION 'Fuel and odometer details must refer to the same vehicle and time.';
        END IF;
        IF (current_fuel.id IS NOT NULL AND (fuel_item.id <> current_fuel.id OR
            fuel_item.updated_at IS DISTINCT FROM current_fuel.updated_at)) OR
            (current_fuel.id IS NULL AND fuel_item.updated_at IS NOT NULL) THEN
            RAISE EXCEPTION 'This fuel entry changed elsewhere. Reload before retrying.';
        END IF;
        INSERT INTO public.fuel_entries (id, user_id, vehicle_id, transaction_date, amount, price_per_litre, fuel_quantity,
            odometer_log_id, is_full_tank, fuel_station, location, receipt_image_path, notes)
        VALUES (fuel_item.id, owner_id, log_item.vehicle_id, log_item.reading_date, fuel_item.amount, fuel_item.price_per_litre,
            fuel_item.fuel_quantity, log_item.id, fuel_item.is_full_tank, fuel_item.fuel_station, fuel_item.location,
            fuel_item.receipt_image_path, fuel_item.notes)
        ON CONFLICT (id) DO UPDATE SET transaction_date = excluded.transaction_date, amount = excluded.amount,
            price_per_litre = excluded.price_per_litre, fuel_quantity = excluded.fuel_quantity, is_full_tank = excluded.is_full_tank,
            fuel_station = excluded.fuel_station, location = excluded.location, receipt_image_path = excluded.receipt_image_path,
            notes = excluded.notes WHERE fuel_entries.user_id = owner_id AND fuel_entries.odometer_log_id = log_item.id;
        IF NOT FOUND THEN RAISE EXCEPTION 'Fuel entry ID is unavailable.'; END IF;
    END IF;

    PERFORM fuellens_private.assert_odometer(owner_id, log_item.vehicle_id);
    INSERT INTO fuellens_private.operations(user_id, operation_id, payload_hash) VALUES (owner_id, p_operation, content_hash);
END;
$$;

CREATE FUNCTION public.delete_entry(p_id uuid, p_version timestamptz) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE owner_id uuid := fuellens_private.lock_account();
DECLARE vehicle uuid;
BEGIN
    DELETE FROM public.odometer_logs WHERE user_id = owner_id AND id = p_id AND updated_at = p_version RETURNING vehicle_id INTO vehicle;
    IF NOT FOUND THEN RAISE EXCEPTION 'This entry changed or was removed. Reload before retrying.'; END IF;
    PERFORM fuellens_private.assert_odometer(owner_id, vehicle);
END;
$$;

REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA fuellens_private FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.save_vehicle(jsonb), public.save_settings(jsonb), public.save_entry(uuid,jsonb,jsonb),
    public.delete_entry(uuid,timestamptz) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.save_vehicle(jsonb), public.save_settings(jsonb), public.save_entry(uuid,jsonb,jsonb),
    public.delete_entry(uuid,timestamptz) TO authenticated;
