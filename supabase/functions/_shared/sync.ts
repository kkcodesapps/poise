import type { SupabaseClient } from "npm:@supabase/supabase-js@2";
import { plaid, type PlaidAccount, type SyncResponse } from "./plaid.ts";
import { decrypt } from "./crypto.ts";
import { classify, merchantKey, roleFor, ruleKind } from "./classify.ts";
import { notifyAfterSync, notifyWatchTriggered, type WrittenRow } from "./notify.ts";

export interface ItemRow {
  id: string;
  user_id: string;
  provider_item_id: string;
  access_token_enc: string;
  sync_cursor: string | null;
}

/** Upserts the provider's accounts for an item and returns provider_account_id → accounts.id. */
export async function upsertAccounts(db: SupabaseClient, item: ItemRow, accounts: PlaidAccount[]): Promise<Map<string, string>> {
  if (accounts.length) {
    const rows = accounts.map((a) => ({
      item_id: item.id,
      user_id: item.user_id,
      provider_account_id: a.account_id,
      name: a.official_name ?? a.name,
      mask: a.mask ?? null,
      type: a.type,
      subtype: a.subtype ?? null,
      available: a.balances.available ?? null,
      current: a.balances.current ?? 0,
      credit_limit: a.balances.limit ?? null,
      currency: a.balances.iso_currency_code ?? "USD",
      balance_at: new Date().toISOString(),
    }));
    // Role is only set on insert so the user's choice survives later syncs.
    const { data: existing } = await db.from("accounts").select("provider_account_id").eq("item_id", item.id);
    const known = new Set((existing ?? []).map((r: { provider_account_id: string }) => r.provider_account_id));
    const withRole = rows.map((r, i) => (known.has(r.provider_account_id) ? r : { ...r, role: roleFor(accounts[i]) }));
    const { error } = await db.from("accounts").upsert(withRole, { onConflict: "item_id,provider_account_id" });
    if (error) throw error;
  }
  const { data } = await db.from("accounts").select("id, provider_account_id").eq("item_id", item.id);
  return new Map((data ?? []).map((r: { id: string; provider_account_id: string }) => [r.provider_account_id, r.id]));
}

/** Walks /transactions/sync from the stored position, applying merchant rules, until the provider has no more.
 *  `notify` is off for an item's first walk (nobody wants 90 days of pushes) and on for webhooks. */
export async function syncItem(db: SupabaseClient, item: ItemRow, notify = true): Promise<{ added: number; modified: number; removed: number }> {
  const token = await decrypt(item.access_token_enc);
  const { data: ruleRows } = await db.from("merchant_rules").select("matcher, category, kind").eq("user_id", item.user_id);
  const rules = new Map((ruleRows ?? []).map((r: { matcher: string; category: string | null; kind: string | null }) => [r.matcher, r]));

  let cursor = item.sync_cursor ?? undefined;
  let hasMore = true;
  const totals = { added: 0, modified: 0, removed: 0 };

  while (hasMore) {
    const res = await plaid<SyncResponse>("/transactions/sync", {
      access_token: token,
      cursor,
      count: 500,
      options: { include_personal_finance_category: true },
    });
    const accountIDs = await upsertAccounts(db, item, res.accounts ?? []);

    const rows = [...res.added, ...res.modified].flatMap((t) => {
      const accountID = accountIDs.get(t.account_id);
      if (!accountID) return [];
      const merchant = t.merchant_name ?? t.name;
      const auto = classify(t);
      const rule = rules.get(merchantKey(merchant));
      return [{
        account_id: accountID,
        user_id: item.user_id,
        provider_txn_id: t.transaction_id,
        pending: t.pending,
        pending_txn_id: t.pending_transaction_id ?? null,
        amount: -t.amount,
        currency: t.iso_currency_code ?? "USD",
        merchant,
        raw_name: t.name,
        authorized_date: t.authorized_date ?? null,
        authorized_at: realTime(t.authorized_datetime),
        posted_date: t.date,
        kind: ruleKind(rule?.kind, t.amount < 0) ?? auto.kind,
        category: rule?.category ?? auto.category,
        provider_category: t.personal_finance_category?.detailed ?? null,
        classified_by: rule ? "rule" : "auto",
        logo_url: t.logo_url ?? t.counterparties?.find((c) => c.logo_url)?.logo_url ?? null,
      }];
    });
    let written: WrittenRow[] = [];
    if (rows.length) {
      const { data, error } = await db.from("transactions").upsert(rows, { onConflict: "account_id,provider_txn_id" }).select("id, merchant, posted_date, kind, pending, amount, provider_category, account_id, created_at, category, pending_txn_id, authorized_date");
      if (error) throw error;
      written = (data ?? []) as WrittenRow[];
    }
    // A posted charge arrives as a *new* row, so anything the phone wrote onto the pending one — the merchant's order
    // number — belongs to it and has to move across, or every Amazon order is lost the moment the charge settles.
    await carryOrderRefs(db, item.user_id, written);
    // And the time it was first seen, which caps the day it's shown on.
    await carrySeen(db, item.user_id, written);
    // Removals first: a charge that just posted arrives as a new row while its pending twin is still here, and a
    // notification sent before the twin is gone reads it as being charged twice.
    if (res.removed.length) {
      const { error } = await db.from("transactions")
        .update({ deleted_at: new Date().toISOString() })
        .eq("user_id", item.user_id)
        .in("provider_txn_id", res.removed.map((r) => r.transaction_id));
      if (error) throw error;
    }
    if (written.length) {
      await triggerMerchantWatches(db, item.user_id, written, notify);
      await notifyAfterSync(db, item.user_id, written, { firstSync: !notify });
    }

    totals.added += res.added.length; totals.modified += res.modified.length; totals.removed += res.removed.length;
    cursor = res.next_cursor; hasMore = res.has_more;
    const { error } = await db.from("items")
      .update({ sync_cursor: cursor, last_synced_at: new Date().toISOString(), status: "ok" })
      .eq("id", item.id);
    if (error) throw error;
  }
  return totals;
}


/** A provider timestamp worth trusting. Some banks send midnight UTC when they only know the date, which would read as
 *  the evening before in America; those are left to the date. */
export function realTime(iso: string | null | undefined): string | null {
  if (!iso || /T00:00:00(\.0+)?(Z|[+-]00:?00)$/.test(iso)) return null;
  return iso;
}

/** Gives the posted row the time its pending twin was first seen, when that's earlier. */
async function carrySeen(db: SupabaseClient, userID: string, written: WrittenRow[]) {
  const replacing = written.filter((r) => r.pending_txn_id);
  if (!replacing.length) return;
  const { data: previous } = await db.from("transactions")
    .select("provider_txn_id, account_id, seen_at")
    .eq("user_id", userID)
    .in("provider_txn_id", replacing.map((r) => r.pending_txn_id as string));
  for (const old of previous ?? []) {
    const row = replacing.find((r) => r.pending_txn_id === old.provider_txn_id && r.account_id === old.account_id);
    if (!row) continue;
    await db.from("transactions").update({ seen_at: old.seen_at }).eq("id", row.id).gt("seen_at", old.seen_at);
  }
}

/** Moves a merchant's order number from the pending row to the posted row that replaces it. */
async function carryOrderRefs(db: SupabaseClient, userID: string, written: WrittenRow[]) {
  const replacing = written.filter((r) => r.pending_txn_id);
  if (!replacing.length) return;
  const { data: previous } = await db.from("transactions")
    .select("provider_txn_id, order_ref")
    .eq("user_id", userID)
    .in("provider_txn_id", replacing.map((r) => r.pending_txn_id as string))
    .not("order_ref", "is", null);
  for (const old of previous ?? []) {
    const row = replacing.find((r) => r.pending_txn_id === old.provider_txn_id);
    if (!row) continue;
    await db.from("transactions").update({ order_ref: old.order_ref }).eq("id", row.id).is("order_ref", null);
  }
}

/** A charge from a merchant the user asked to be told about: mark the watch triggered, and say so. */
export async function triggerMerchantWatches(db: SupabaseClient, userID: string, rows: { id: string; merchant: string; posted_date: string; kind: string; amount?: number }[], notify = true) {
  const { data: watches } = await db.from("watches").select("id, matcher, merchant, created_at").eq("user_id", userID).eq("kind", "merchant").eq("status", "watching");
  if (!watches?.length) return;
  for (const w of watches) {
    const hit = rows.find((r) => (r.kind === "spend" || r.kind === "untracked") && merchantKey(r.merchant) === w.matcher && new Date(r.posted_date) > new Date(w.created_at));
    if (hit) {
      await db.from("watches").update({ status: "triggered", resolved_at: new Date().toISOString(), resolved_transaction_id: hit.id }).eq("id", w.id);
      if (notify) await notifyWatchTriggered(db, userID, w.merchant, hit.amount ?? 0, hit.id);
    }
  }
}
