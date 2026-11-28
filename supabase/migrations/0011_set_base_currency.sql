-- =============================================================
-- Mongeton — une seule devise pour toute l'app.
-- Changer la devise principale CONVERTIT réellement les données de l'utilisateur :
-- comptes (solde initial), transactions, plafonds des challenges et alertes.
-- Taux : table exchange_rates (unités de la devise pour 1 USD).
-- =============================================================

create or replace function public.set_base_currency(p_currency public.currency_code)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid  uuid := auth.uid();
  v_old  public.currency_code;
  v_to   numeric;
  v_from numeric;
  v_dec  int     := case when p_currency = 'XOF' then 0 else 2 end;
  -- Les montants doivent rester > 0 : plus petite unité de la devise.
  v_min  numeric := case when p_currency = 'XOF' then 1 else 0.01 end;
begin
  if v_uid is null then raise exception 'not authenticated'; end if;
  select rate into v_to from public.exchange_rates where currency = p_currency;
  if v_to is null then raise exception 'unknown currency %', p_currency; end if;
  select base_currency into v_old from public.profiles where id = v_uid;

  -- 1. Transactions : montant débité (devise du compte source).
  update public.transactions t
     set amount = greatest(round(t.amount * v_to / r.rate, v_dec), v_min)
    from public.accounts a
    join public.exchange_rates r on r.currency = a.currency
   where t.account_id = a.id and a.user_id = v_uid and a.currency <> p_currency;

  -- 2. Transferts : montant crédité (devise du compte destination).
  update public.transactions t
     set to_amount = greatest(round(t.to_amount * v_to / r.rate, v_dec), v_min)
    from public.accounts a
    join public.exchange_rates r on r.currency = a.currency
   where t.to_account_id = a.id and a.user_id = v_uid
     and a.currency <> p_currency and t.to_amount is not null;

  -- Tous les comptes sont maintenant dans la même devise : le montant crédité = le montant débité.
  update public.transactions t
     set to_amount = null
   where t.user_id = v_uid and t.type = 'transfer' and t.to_amount is not null;

  -- 3. Comptes : solde initial converti, devise unique.
  update public.accounts a
     set initial_balance = round(a.initial_balance * v_to / r.rate, v_dec),
         currency = p_currency
    from public.exchange_rates r
   where r.currency = a.currency and a.user_id = v_uid and a.currency <> p_currency;

  -- 4. Challenges et alertes : exprimés dans l'ancienne devise principale.
  if v_old is not null and v_old <> p_currency then
    select rate into v_from from public.exchange_rates where currency = v_old;
    update public.challenges
       set amount = greatest(round(amount * v_to / v_from, v_dec), v_min)
     where user_id = v_uid;
    update public.challenge_alerts
       set spent = round(spent * v_to / v_from, v_dec)
     where user_id = v_uid;
  end if;

  update public.profiles set base_currency = p_currency where id = v_uid;
end;
$$;

revoke all on function public.set_base_currency(public.currency_code) from public;
grant execute on function public.set_base_currency(public.currency_code) to authenticated;

-- La devise ne se change plus que par la fonction ci-dessus (sinon comptes et profil divergent).
revoke update on public.profiles from authenticated;
grant update (display_name, language, religious_enabled, country) on public.profiles to authenticated;
