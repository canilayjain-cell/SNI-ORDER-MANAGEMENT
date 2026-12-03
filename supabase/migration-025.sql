-- ============================================================================
-- SNI Order System — migration 025: micro-coated finish and billing workflow
-- Run in Supabase: Project > SQL Editor > New query > paste > Run.
-- Safe to re-run.
-- ============================================================================

alter table public.orders add column if not exists coating_option text;
alter table public.orders drop constraint if exists orders_coating_option_check;
alter table public.orders add constraint orders_coating_option_check
  check (coating_option is null or coating_option in ('Texture', '3D', 'Glossy'));

alter table public.orders add column if not exists billing_status text not null default 'unbilled';
alter table public.orders drop constraint if exists orders_billing_status_check;
alter table public.orders add constraint orders_billing_status_check
  check (billing_status in ('unbilled', 'billed'));

create or replace function public.place_order_multi(
  p_party text, p_placed_by text, p_delivery date, p_reminder_days integer,
  p_notes text, p_photo_urls text[], p_items jsonb, p_assigned_to uuid default null
)
returns setof public.orders
language plpgsql security definer set search_path = public
as $$
declare
  v_serial integer;
  v_fy text;
  v_order_no text;
  v_seq_base integer;
  v_line_count integer;
  v_idx integer := 0;
  v_item jsonb;
  v_length numeric;
  v_breadth numeric;
  v_qty integer;
  v_area numeric;
  v_total numeric;
  v_order public.orders;
  v_photo text;
  v_month integer := extract(month from now())::int;
  v_year integer := extract(year from now())::int;
  v_fy_start integer;
  v_assigned_name text;
  v_design_number text;
  v_design_photo text;
  v_assigned_to uuid;
  v_photos text[];
  v_door_type text;
  v_coating_option text;
begin
  if public.can_place_orders() is not true then
    raise exception 'This account is not allowed to place orders';
  end if;

  v_line_count := jsonb_array_length(p_items);
  if v_line_count is null or v_line_count = 0 then
    raise exception 'An order needs at least one item';
  end if;

  v_fy_start := case when v_month >= 4 then v_year else v_year - 1 end;
  v_fy := lpad((v_fy_start % 100)::text, 2, '0') || '-' || lpad(((v_fy_start + 1) % 100)::text, 2, '0');

  insert into public.order_counters (fy, last_serial) values (v_fy, 1)
    on conflict (fy) do update set last_serial = order_counters.last_serial + 1
    returning last_serial into v_serial;
  v_order_no := 'SNI / ' || v_fy || ' / ' || lpad(v_serial::text, 3, '0');

  select coalesce(max(sequence), 0) into v_seq_base
    from public.orders where status in ('pending','in_progress');

  for v_item in select * from jsonb_array_elements(p_items)
  loop
    v_idx := v_idx + 1;
    v_length := (v_item->>'length')::numeric;
    v_breadth := (v_item->>'breadth')::numeric;
    v_qty := coalesce((v_item->>'qty')::integer, 1);
    v_area := (v_length * v_breadth) / 92903.0;
    v_total := v_area * v_qty;
    v_design_number := nullif(btrim(v_item->>'design_number'), '');
    v_door_type := nullif(btrim(v_item->>'door_type'), '');
    v_coating_option := nullif(btrim(v_item->>'coating_option'), '');

    if lower(coalesce(v_door_type, '')) = 'micro coated door'
      and coalesce(v_coating_option, '') not in ('Texture', '3D', 'Glossy') then
      raise exception 'A valid coating option is required for Micro Coated Door';
    end if;

    v_photos := case when v_item ? 'photo_urls'
      then array(select jsonb_array_elements_text(v_item->'photo_urls'))
      else p_photo_urls end;

    v_assigned_to := coalesce(nullif(v_item->>'assigned_to', '')::uuid, p_assigned_to);
    v_assigned_name := null;
    if v_assigned_to is not null then
      select coalesce(nullif(btrim(full_name), ''), email) into v_assigned_name
        from public.profiles where id = v_assigned_to and (role = 'floor_manager' or assignable);
      if v_assigned_name is null then
        raise exception 'The selected floor manager was not found';
      end if;
    end if;

    select photo_url into v_design_photo from public.option_lists
      where list_type = 'design_number' and value = v_design_number;

    insert into public.orders (
      order_no, line_no, line_count, serial_num, party, placed_by, assigned_to, assigned_to_name,
      thick, panel, printing, packing_type, door_type, coating_option, design_number, design_photo_url,
      length_mm, breadth_mm, qty, area_sqft, total_sqft, design,
      delivery_date, reminder_days, reminder_date, notes, status, sequence, created_by
    ) values (
      v_order_no, v_idx, v_line_count, v_serial, p_party, nullif(btrim(p_placed_by), ''),
      v_assigned_to, v_assigned_name,
      v_item->>'thick', v_item->>'panel', nullif(btrim(v_item->>'printing'), ''),
      nullif(btrim(v_item->>'packing_type'), ''), v_door_type, v_coating_option, v_design_number, v_design_photo,
      v_length, v_breadth, v_qty, v_area, v_total, coalesce(v_item->>'design', '2D'),
      p_delivery, p_reminder_days, p_delivery - p_reminder_days,
      nullif(btrim(case when v_item ? 'notes' then v_item->>'notes' else p_notes end), ''),
      'pending', v_seq_base + v_idx, auth.uid()
    ) returning * into v_order;

    insert into public.order_history (order_id, status, changed_by)
      values (v_order.id, 'pending', auth.uid());

    if v_photos is not null then
      foreach v_photo in array v_photos loop
        insert into public.order_photos (order_id, url) values (v_order.id, v_photo);
      end loop;
    end if;

    return next v_order;
  end loop;
end;
$$;

drop function if exists public.admin_edit_order_item(
  uuid, uuid, text, text, text, text, numeric, numeric, integer, text, date, text,
  text, text, integer, text[], text, text
);

create or replace function public.admin_edit_order_item(
  p_order_id uuid, p_assigned_to uuid, p_thick text, p_panel text, p_door_type text, p_design_number text,
  p_length numeric, p_breadth numeric, p_qty integer, p_design text, p_delivery date, p_notes text,
  p_party text default null, p_placed_by text default null, p_reminder_days integer default null,
  p_photo_urls text[] default null, p_printing text default null, p_packing_type text default null,
  p_coating_option text default null
)
returns public.orders
language plpgsql security definer set search_path = public
as $$
declare
  v_old public.orders;
  v_order public.orders;
  v_design_number text := nullif(btrim(p_design_number), '');
  v_design_photo text;
  v_assigned_name text;
  v_area numeric;
  v_party text := nullif(btrim(p_party), '');
  v_placed_by text := nullif(btrim(p_placed_by), '');
  v_reminder_days integer;
  v_packing_type text := nullif(btrim(p_packing_type), '');
  v_door_type text := nullif(btrim(p_door_type), '');
  v_coating_option text := nullif(btrim(p_coating_option), '');
begin
  if public.is_admin() is not true then
    raise exception 'Only admin accounts can edit orders';
  end if;

  select * into v_old from public.orders where id = p_order_id for update;
  if v_old.id is null or v_old.status not in ('pending','in_progress') then
    raise exception 'Order not found, or it is no longer in the floor queue';
  end if;

  if nullif(btrim(p_thick), '') is null or nullif(btrim(p_panel), '') is null then
    raise exception 'Thickness and panel are required';
  end if;
  if coalesce(p_length, 0) <= 0 or coalesce(p_breadth, 0) <= 0 or coalesce(p_qty, 0) <= 0 then
    raise exception 'Length, breadth and quantity must be greater than zero';
  end if;
  if p_delivery is null then
    raise exception 'Delivery date is required';
  end if;
  if lower(coalesce(v_door_type, '')) = 'micro coated door'
    and coalesce(v_coating_option, '') not in ('Texture', '3D', 'Glossy') then
    raise exception 'A valid coating option is required for Micro Coated Door';
  end if;

  if p_assigned_to is not null then
    select coalesce(nullif(btrim(full_name), ''), email) into v_assigned_name
      from public.profiles where id = p_assigned_to and (role = 'floor_manager' or assignable);
    if v_assigned_name is null then
      raise exception 'The selected floor manager was not found';
    end if;
  end if;

  v_design_photo := v_old.design_photo_url;
  if v_design_number is distinct from v_old.design_number then
    select photo_url into v_design_photo from public.option_lists
      where list_type = 'design_number' and value = v_design_number;
  end if;

  v_reminder_days := coalesce(p_reminder_days, v_old.reminder_days);
  if v_reminder_days < 0 then
    raise exception 'Reminder days cannot be negative';
  end if;

  v_area := (p_length * p_breadth) / 92903.0;

  update public.orders set
    assigned_to = p_assigned_to,
    assigned_to_name = v_assigned_name,
    thick = btrim(p_thick),
    panel = btrim(p_panel),
    printing = case when p_printing is null then printing else nullif(btrim(p_printing), '') end,
    door_type = v_door_type,
    coating_option = case when p_coating_option is null then coating_option else v_coating_option end,
    design_number = v_design_number,
    design_photo_url = v_design_photo,
    length_mm = p_length,
    breadth_mm = p_breadth,
    qty = p_qty,
    area_sqft = v_area,
    total_sqft = v_area * p_qty,
    design = p_design,
    delivery_date = p_delivery,
    reminder_days = v_reminder_days,
    reminder_date = p_delivery - v_reminder_days,
    notes = nullif(btrim(p_notes), '')
  where id = p_order_id
  returning * into v_order;

  if v_party is not null or v_placed_by is not null or v_packing_type is not null then
    update public.orders set
      party = coalesce(v_party, party),
      placed_by = coalesce(v_placed_by, placed_by),
      packing_type = coalesce(v_packing_type, packing_type)
    where order_no = v_old.order_no;
    select * into v_order from public.orders where id = p_order_id;
  end if;

  if v_party is not null then
    insert into public.option_lists (list_type, value) values ('party', v_party)
      on conflict (list_type, value) do nothing;
  end if;

  if p_photo_urls is not null then
    delete from public.order_photos where order_id = p_order_id;
    insert into public.order_photos (order_id, url) select p_order_id, unnest(p_photo_urls);
  end if;

  return v_order;
end;
$$;

grant execute on function public.admin_edit_order_item(
  uuid, uuid, text, text, text, text, numeric, numeric, integer, text, date, text,
  text, text, integer, text[], text, text, text
) to authenticated;

create or replace function public.set_order_billing_status(p_order_no text, p_status text)
returns void
language plpgsql security definer set search_path = public
as $$
begin
  if public.is_admin() is not true then
    raise exception 'Only admin accounts can update billing status';
  end if;
  if p_status not in ('unbilled', 'billed') then
    raise exception 'Billing status must be unbilled or billed';
  end if;
  if not exists (
    select 1 from public.orders
    where order_no = p_order_no and status = 'dispatched'
  ) then
    raise exception 'No dispatched items found for this order';
  end if;
  if exists (
    select 1 from public.orders
    where order_no = p_order_no and status not in ('dispatched', 'cancelled')
  ) or (
    select count(*) from public.orders where order_no = p_order_no
  ) <> (
    select max(line_count) from public.orders where order_no = p_order_no
  ) then
    raise exception 'All items must be dispatched or cancelled before billing';
  end if;

  update public.orders
    set billing_status = p_status
    where order_no = p_order_no and status = 'dispatched';
end;
$$;

revoke all on function public.set_order_billing_status(text, text) from public, anon;
grant execute on function public.set_order_billing_status(text, text) to authenticated;

notify pgrst, 'reload schema';
