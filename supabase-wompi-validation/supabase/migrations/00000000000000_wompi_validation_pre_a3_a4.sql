CREATE TYPE public.order_status AS ENUM (
  'pending', 'confirmed', 'processing', 'shipped', 'delivered', 'cancelled',
  'refunded', 'pending_payment', 'paid', 'payment_review'
);
CREATE TYPE public.payment_status AS ENUM (
  'pending', 'paid', 'failed', 'refunded', 'cancelled'
);
CREATE TYPE public.shipment_status AS ENUM (
  'pending', 'preparing', 'shipped', 'delivered', 'returned', 'cancelled'
);

CREATE TABLE public.profiles (
  id uuid PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
  role text NOT NULL DEFAULT 'CUSTOMER',
  is_active boolean NOT NULL DEFAULT true
);

CREATE TABLE public.audit_logs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  actor_id uuid,
  action text NOT NULL,
  entity text NOT NULL,
  entity_id uuid NOT NULL,
  after_data jsonb NOT NULL DEFAULT '{}'::jsonb,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp()
);

CREATE TABLE public.categories (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name text NOT NULL,
  slug text NOT NULL UNIQUE,
  is_active boolean NOT NULL DEFAULT true
);

CREATE TABLE public.products (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  category_id uuid NOT NULL REFERENCES public.categories(id) ON DELETE RESTRICT,
  name text NOT NULL,
  slug text NOT NULL UNIQUE,
  sku text NOT NULL UNIQUE,
  brand text NOT NULL,
  price numeric(12,2) NOT NULL CHECK (price >= 0),
  stock integer NOT NULL DEFAULT 0 CHECK (stock >= 0),
  is_active boolean NOT NULL DEFAULT true,
  shipping_weight_grams integer,
  shipping_length_cm numeric(8,2),
  shipping_width_cm numeric(8,2),
  shipping_height_cm numeric(8,2),
  shipping_declared_value_cop numeric(12,2),
  shipping_units_per_guide integer,
  CONSTRAINT products_shipping_weight_positive
    CHECK (shipping_weight_grams IS NULL OR shipping_weight_grams > 0),
  CONSTRAINT products_shipping_length_positive
    CHECK (shipping_length_cm IS NULL OR shipping_length_cm > 0),
  CONSTRAINT products_shipping_width_positive
    CHECK (shipping_width_cm IS NULL OR shipping_width_cm > 0),
  CONSTRAINT products_shipping_height_positive
    CHECK (shipping_height_cm IS NULL OR shipping_height_cm > 0),
  CONSTRAINT products_shipping_declared_value_positive
    CHECK (shipping_declared_value_cop IS NULL OR shipping_declared_value_cop > 0),
  CONSTRAINT products_shipping_units_valid
    CHECK (shipping_units_per_guide IS NULL OR shipping_units_per_guide = 1)
);

CREATE TABLE public.orders (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  order_number text NOT NULL UNIQUE,
  user_id uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
  email text NOT NULL,
  customer_name text NOT NULL,
  phone text,
  status public.order_status NOT NULL DEFAULT 'pending',
  payment_status public.payment_status NOT NULL DEFAULT 'pending',
  shipment_status public.shipment_status NOT NULL DEFAULT 'pending',
  currency char(3) NOT NULL DEFAULT 'COP',
  subtotal numeric(12,2) NOT NULL DEFAULT 0,
  discount_amount numeric(12,2) NOT NULL DEFAULT 0,
  shipping_amount numeric(12,2) NOT NULL DEFAULT 0,
  total numeric(12,2) NOT NULL DEFAULT 0,
  payment_provider text,
  payment_reference text,
  shipping_method text,
  tracking_number text,
  shipping_address jsonb NOT NULL DEFAULT '{}'::jsonb,
  notes text,
  expires_at timestamptz,
  idempotency_key uuid,
  request_hash text,
  shipping_provider text,
  shipping_quote_id uuid,
  shipping_quote_snapshot jsonb,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  updated_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT orders_request_hash_format
    CHECK (request_hash IS NULL OR request_hash ~ '^[0-9a-f]{64}$'),
  CONSTRAINT orders_shipping_provider_valid
    CHECK (shipping_provider IS NULL OR shipping_provider = 'coordinadora'),
  CONSTRAINT orders_shipping_quote_snapshot_object
    CHECK (shipping_quote_snapshot IS NULL OR jsonb_typeof(shipping_quote_snapshot) = 'object')
);

CREATE TABLE public.order_items (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  order_id uuid NOT NULL,
  product_id uuid,
  variant_id uuid,
  product_name text NOT NULL,
  sku text,
  image_path text,
  quantity integer NOT NULL CHECK (quantity > 0),
  unit_price numeric(12,2) NOT NULL CHECK (unit_price >= 0),
  total_price numeric(12,2) NOT NULL CHECK (total_price >= 0),
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT order_items_order_id_fkey
    FOREIGN KEY (order_id) REFERENCES public.orders(id) ON DELETE CASCADE,
  CONSTRAINT order_items_product_id_fkey
    FOREIGN KEY (product_id) REFERENCES public.products(id) ON DELETE SET NULL
);

GRANT USAGE ON SCHEMA public TO anon, authenticated, service_role;
GRANT ALL ON ALL TABLES IN SCHEMA public TO postgres, service_role;