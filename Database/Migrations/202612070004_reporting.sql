CREATE FUNCTION public.distance_segments(p_vehicle uuid, p_timezone text DEFAULT 'Asia/Kolkata')
RETURNS TABLE (log_id uuid, first_day date, last_day date, distance numeric, confirmed_daily boolean)
LANGUAGE sql STABLE SECURITY INVOKER SET search_path = '' AS $$
    WITH readings AS (
        SELECT id, reading_type, odometer_reading AS reading,
            (reading_date AT TIME ZONE p_timezone)::date AS day,
            lag((reading_date AT TIME ZONE p_timezone)::date) OVER sequence AS prior_day,
            lag(odometer_reading) OVER sequence AS prior_reading
        FROM public.odometer_logs WHERE vehicle_id = p_vehicle
        WINDOW sequence AS (ORDER BY reading_date)
    )
    SELECT id, prior_day, day, reading - prior_reading, prior_day = day
    FROM readings WHERE prior_reading IS NOT NULL AND reading_type <> 'Replacement' AND reading >= prior_reading;
$$;

CREATE FUNCTION public.full_tank_mileage(p_vehicle uuid, p_timezone text DEFAULT 'Asia/Kolkata')
RETURNS TABLE (first_day date, last_day date, distance numeric, litres numeric, km_per_litre numeric)
LANGUAGE sql STABLE SECURITY INVOKER SET search_path = '' AS $$
    WITH purchases AS (
        SELECT f.is_full_tank, f.transaction_date, o.odometer_reading,
            sum(f.fuel_quantity) OVER (ORDER BY f.transaction_date, f.id) AS running_litres,
            count(*) FILTER (WHERE o.id IS NULL) OVER (ORDER BY f.transaction_date, f.id) AS unlinked
        FROM public.fuel_entries f LEFT JOIN public.odometer_logs o ON o.id = f.odometer_log_id
        WHERE f.vehicle_id = p_vehicle
    ), filled AS (
        SELECT transaction_date AS closed, lag(transaction_date) OVER refill AS opened,
            odometer_reading - lag(odometer_reading) OVER refill AS distance,
            running_litres - lag(running_litres) OVER refill AS litres,
            unlinked - lag(unlinked) OVER refill AS gaps
        FROM purchases WHERE is_full_tank AND odometer_reading IS NOT NULL
        WINDOW refill AS (ORDER BY transaction_date)
    )
    SELECT (opened AT TIME ZONE p_timezone)::date, (closed AT TIME ZONE p_timezone)::date,
        f.distance, f.litres, f.distance / f.litres
    FROM filled f WHERE f.distance > 0 AND f.litres > 0 AND gaps = 0 AND NOT EXISTS (
        SELECT 1 FROM public.odometer_logs o WHERE o.vehicle_id = p_vehicle AND o.reading_type = 'Replacement'
            AND o.reading_date > f.opened AND o.reading_date <= f.closed
    );
$$;

CREATE FUNCTION public.dashboard_summary(p_vehicle uuid, p_from date, p_to date, p_timezone text DEFAULT 'Asia/Kolkata')
RETURNS jsonb LANGUAGE sql STABLE SECURITY INVOKER SET search_path = '' AS $$
    WITH purchases AS (
        SELECT coalesce(sum(amount), 0) expense, coalesce(sum(fuel_quantity), 0) litres, count(*) refills
        FROM public.fuel_entries WHERE vehicle_id = p_vehicle AND (transaction_date AT TIME ZONE p_timezone)::date BETWEEN p_from AND p_to
    ), driven AS (
        SELECT sum(distance) distance, coalesce(sum(distance) FILTER (WHERE NOT confirmed_daily), 0) unallocated
        FROM public.distance_segments(p_vehicle, p_timezone) WHERE first_day >= p_from AND last_day <= p_to
    ), measured AS (
        SELECT sum(distance) / nullif(sum(litres), 0) mileage FROM public.full_tank_mileage(p_vehicle, p_timezone)
        WHERE first_day >= p_from AND last_day <= p_to
    ), last_price AS (
        SELECT price_per_litre price FROM public.fuel_entries WHERE vehicle_id = p_vehicle
            AND (transaction_date AT TIME ZONE p_timezone)::date <= p_to ORDER BY transaction_date DESC LIMIT 1
    ), last_log AS (
        SELECT odometer_reading latest FROM public.odometer_logs WHERE vehicle_id = p_vehicle
            AND (reading_date AT TIME ZONE p_timezone)::date <= p_to ORDER BY reading_date DESC LIMIT 1
    )
    SELECT jsonb_build_object('expense', p.expense, 'distance', d.distance, 'litres', p.litres,
        'actual_mileage', m.mileage, 'expense_per_km', p.expense / nullif(d.distance, 0),
        'estimated_litres', d.distance / coalesce(m.mileage, v.expected_mileage),
        'estimated_cost', (d.distance / coalesce(m.mileage, v.expected_mileage)) * coalesce(p.expense / nullif(p.litres, 0), lp.price),
        'refills', p.refills, 'latest', ll.latest, 'unallocated_distance', d.unallocated,
        'estimated_mileage', CASE WHEN m.mileage IS NULL THEN v.expected_mileage END)
    FROM public.vehicles v CROSS JOIN purchases p CROSS JOIN driven d CROSS JOIN measured m
        LEFT JOIN last_price lp ON true LEFT JOIN last_log ll ON true
    WHERE v.id = p_vehicle AND p_from <= p_to;
$$;

REVOKE EXECUTE ON FUNCTION public.distance_segments(uuid,text), public.full_tank_mileage(uuid,text),
    public.dashboard_summary(uuid,date,date,text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.distance_segments(uuid,text), public.full_tank_mileage(uuid,text),
    public.dashboard_summary(uuid,date,date,text) TO authenticated;
