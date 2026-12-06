CREATE SCHEMA IF NOT EXISTS fuellens_private;
REVOKE ALL ON SCHEMA fuellens_private FROM PUBLIC;

CREATE TABLE public.profiles (
    id uuid PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
    full_name text NOT NULL,
    email text NOT NULL,
    avatar_url text,
    created_at timestamptz NOT NULL DEFAULT now(),
    updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE public.approved_users (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    email text NOT NULL UNIQUE CHECK (email = lower(email) AND email ~ '^[a-z0-9._+%-]+@gmail[.]com$'),
    is_active boolean NOT NULL DEFAULT true,
    created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE public.vehicles (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
    vehicle_name text NOT NULL CHECK (length(btrim(vehicle_name)) BETWEEN 1 AND 60),
    vehicle_type text NOT NULL CHECK (vehicle_type IN ('Bike', 'Scooter', 'Car', 'Other')),
    manufacturer text NOT NULL CHECK (length(btrim(manufacturer)) BETWEEN 1 AND 60),
    model text NOT NULL CHECK (length(btrim(model)) BETWEEN 1 AND 60),
    registration_number text CHECK (length(registration_number) <= 30),
    fuel_type text NOT NULL CHECK (fuel_type IN ('Petrol', 'Diesel', 'CNG', 'Electric', 'Other')),
    tank_capacity numeric(6,2) CHECK (tank_capacity > 0),
    initial_odometer numeric(12,2) NOT NULL CHECK (initial_odometer >= 0),
    expected_mileage numeric(6,2) CHECK (expected_mileage > 0),
    image_path text CHECK (image_path ~ ('^' || user_id || '/vehicle-[0-9a-f-]{36}[.]jpg$')),
    is_default boolean NOT NULL DEFAULT false,
    is_active boolean NOT NULL DEFAULT true,
    created_at timestamptz NOT NULL DEFAULT now(),
    updated_at timestamptz NOT NULL DEFAULT now(),
    UNIQUE (user_id, id),
    CHECK (NOT is_default OR is_active),
    CHECK (fuel_type IN ('Petrol', 'Diesel') OR (tank_capacity IS NULL AND expected_mileage IS NULL))
);

CREATE UNIQUE INDEX vehicles_one_default ON public.vehicles(user_id) WHERE is_default;
CREATE INDEX vehicles_owner_active ON public.vehicles(user_id, is_active);

CREATE TABLE public.odometer_logs (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id uuid NOT NULL,
    vehicle_id uuid NOT NULL,
    reading_date timestamptz NOT NULL CHECK (isfinite(reading_date)),
    odometer_reading numeric(12,2) NOT NULL CHECK (odometer_reading >= 0),
    reading_type text NOT NULL DEFAULT 'Reading' CHECK (reading_type IN ('Reading', 'Start of day', 'End of day', 'Replacement')),
    image_path text CHECK (image_path ~ ('^' || user_id || '/[0-9a-f-]{36}-odometer[.]jpg$')),
    ocr_detected_value numeric(12,2) CHECK (ocr_detected_value >= 0),
    ocr_confidence numeric(5,2) CHECK (ocr_confidence BETWEEN 0 AND 100),
    is_manually_corrected boolean NOT NULL DEFAULT false,
    notes text CHECK (length(notes) <= 1000),
    created_at timestamptz NOT NULL DEFAULT now(),
    updated_at timestamptz NOT NULL DEFAULT now(),
    FOREIGN KEY (user_id, vehicle_id) REFERENCES public.vehicles(user_id, id) ON DELETE CASCADE,
    UNIQUE (user_id, vehicle_id, id),
    UNIQUE (vehicle_id, reading_date),
    CHECK (reading_type <> 'Replacement' OR coalesce(length(btrim(notes)), 0) > 0)
);

CREATE INDEX odometer_owner_date ON public.odometer_logs(user_id, reading_date DESC);

CREATE TABLE public.fuel_entries (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id uuid NOT NULL,
    vehicle_id uuid NOT NULL,
    transaction_date timestamptz NOT NULL CHECK (isfinite(transaction_date)),
    amount numeric(12,2) NOT NULL CHECK (amount > 0),
    price_per_litre numeric(10,3) NOT NULL CHECK (price_per_litre > 0),
    fuel_quantity numeric(12,3) NOT NULL CHECK (fuel_quantity > 0),
    odometer_log_id uuid UNIQUE,
    is_full_tank boolean NOT NULL DEFAULT false,
    fuel_station text CHECK (length(fuel_station) <= 120),
    location text CHECK (length(location) <= 160),
    receipt_image_path text CHECK (receipt_image_path ~ ('^' || user_id || '/[0-9a-f-]{36}-receipt[.]jpg$')),
    notes text CHECK (length(notes) <= 1000),
    created_at timestamptz NOT NULL DEFAULT now(),
    updated_at timestamptz NOT NULL DEFAULT now(),
    FOREIGN KEY (user_id, vehicle_id) REFERENCES public.vehicles(user_id, id) ON DELETE CASCADE,
    FOREIGN KEY (user_id, vehicle_id, odometer_log_id) REFERENCES public.odometer_logs(user_id, vehicle_id, id) ON DELETE CASCADE,
    CHECK (fuel_quantity = round(amount / price_per_litre, 3) OR amount = round(fuel_quantity * price_per_litre, 2))
);

CREATE INDEX fuel_owner_date ON public.fuel_entries(user_id, transaction_date DESC);
CREATE INDEX fuel_vehicle_date ON public.fuel_entries(vehicle_id, transaction_date);

CREATE TABLE public.user_settings (
    user_id uuid PRIMARY KEY REFERENCES public.profiles(id) ON DELETE CASCADE,
    default_vehicle_id uuid,
    currency text NOT NULL DEFAULT 'INR' CHECK (currency = 'INR'),
    distance_unit text NOT NULL DEFAULT 'km' CHECK (distance_unit = 'km'),
    timezone text NOT NULL DEFAULT 'Asia/Kolkata',
    theme text NOT NULL DEFAULT 'System' CHECK (theme IN ('System', 'Light', 'Dark')),
    reminder_enabled boolean NOT NULL DEFAULT false,
    reminder_time time,
    retain_images boolean NOT NULL DEFAULT false,
    created_at timestamptz NOT NULL DEFAULT now(),
    updated_at timestamptz NOT NULL DEFAULT now(),
    FOREIGN KEY (user_id, default_vehicle_id) REFERENCES public.vehicles(user_id, id) ON DELETE SET NULL (default_vehicle_id),
    CHECK (NOT reminder_enabled OR reminder_time IS NOT NULL)
);

CREATE TABLE fuellens_private.operations (
    user_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
    operation_id uuid NOT NULL,
    payload_hash text NOT NULL,
    created_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (user_id, operation_id)
);
ALTER TABLE fuellens_private.operations ENABLE ROW LEVEL SECURITY;

CREATE FUNCTION fuellens_private.set_updated_at() RETURNS trigger
LANGUAGE plpgsql SET search_path = '' AS $$
BEGIN
    NEW.updated_at := clock_timestamp();
    RETURN NEW;
END;
$$;

CREATE TRIGGER profiles_updated BEFORE UPDATE ON public.profiles FOR EACH ROW EXECUTE FUNCTION fuellens_private.set_updated_at();
CREATE TRIGGER vehicles_updated BEFORE UPDATE ON public.vehicles FOR EACH ROW EXECUTE FUNCTION fuellens_private.set_updated_at();
CREATE TRIGGER odometer_updated BEFORE UPDATE ON public.odometer_logs FOR EACH ROW EXECUTE FUNCTION fuellens_private.set_updated_at();
CREATE TRIGGER fuel_updated BEFORE UPDATE ON public.fuel_entries FOR EACH ROW EXECUTE FUNCTION fuellens_private.set_updated_at();
CREATE TRIGGER settings_updated BEFORE UPDATE ON public.user_settings FOR EACH ROW EXECUTE FUNCTION fuellens_private.set_updated_at();

CREATE FUNCTION fuellens_private.update_profile() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
    IF NEW.email IS NOT NULL THEN
        INSERT INTO public.profiles(id, full_name, email, avatar_url)
        VALUES (NEW.id, left(coalesce(nullif(NEW.raw_user_meta_data->>'full_name', ''),
            nullif(NEW.raw_user_meta_data->>'name', ''), split_part(NEW.email, '@', 1)), 120),
            lower(NEW.email), left(coalesce(NEW.raw_user_meta_data->>'avatar_url', NEW.raw_user_meta_data->>'picture'), 2048))
        ON CONFLICT (id) DO UPDATE SET full_name = excluded.full_name, email = excluded.email, avatar_url = excluded.avatar_url;
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER fuellens_auth_profile AFTER INSERT OR UPDATE OF email, raw_user_meta_data ON auth.users
    FOR EACH ROW EXECUTE FUNCTION fuellens_private.update_profile();

INSERT INTO public.profiles (id, full_name, email, avatar_url)
SELECT id, left(coalesce(nullif(raw_user_meta_data->>'full_name', ''),
    nullif(raw_user_meta_data->>'name', ''), split_part(email, '@', 1)), 120),
    lower(email), left(coalesce(raw_user_meta_data->>'avatar_url', raw_user_meta_data->>'picture'), 2048)
FROM auth.users WHERE email IS NOT NULL ON CONFLICT (id) DO NOTHING;

REVOKE ALL ON ALL FUNCTIONS IN SCHEMA fuellens_private FROM PUBLIC;
