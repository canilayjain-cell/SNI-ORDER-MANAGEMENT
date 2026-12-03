"use client";
import { useMemo, useState } from "react";
import { useOrders } from "@/lib/hooks/useOrders";
import { createClient } from "@/lib/supabase/client";
import { toast } from "@/lib/toast";
import { fmtDate, orderLabel } from "@/lib/format";
import type { BillingStatus, Order } from "@/lib/types";
import { ChevronDown, ChevronRight, RefreshCw } from "lucide-react";

interface BillingOrder {
  orderNo: string;
  items: Order[];
  billingStatus: BillingStatus;
  dispatchedAt: string | null;
}

type BillingFilter = "all" | BillingStatus;

export default function BillingPage() {
  const { orders, loading, loadError, reload } = useOrders();
  const supabase = createClient();
  const [expanded, setExpanded] = useState<string[]>([]);
  const [updating, setUpdating] = useState<string | null>(null);
  const [statusFilter, setStatusFilter] = useState<BillingFilter>("all");

  const billingOrders = useMemo(() => {
    const groups = new Map<string, Order[]>();
    for (const order of orders) {
      if (order.status !== "dispatched" && order.status !== "cancelled") continue;
      const rows = groups.get(order.order_no) ?? [];
      rows.push(order);
      groups.set(order.order_no, rows);
    }

    return Array.from(groups, ([orderNo, items]): BillingOrder | null => {
      const dispatchedItems = items.filter((item) => item.status === "dispatched");
      const allItemsFinal = items.length === items[0].line_count
        && items.every((item) => item.status === "dispatched" || item.status === "cancelled");
      if (dispatchedItems.length === 0 || !allItemsFinal) return null;
      return {
        orderNo,
        items: dispatchedItems.sort((a, b) => a.line_no - b.line_no),
        billingStatus: dispatchedItems.some((item) => item.billing_status === "billed") ? "billed" : "unbilled",
        dispatchedAt: dispatchedItems
          .map((item) => item.dispatched_at)
          .filter((date): date is string => !!date)
          .sort()
          .slice(-1)[0] ?? null,
      };
    }).filter((order): order is BillingOrder => order !== null)
      .sort((a, b) => (b.dispatchedAt ?? "").localeCompare(a.dispatchedAt ?? ""));
  }, [orders]);

  const filteredOrders = useMemo(
    () => statusFilter === "all"
      ? billingOrders
      : billingOrders.filter((order) => order.billingStatus === statusFilter),
    [billingOrders, statusFilter]
  );

  function toggleExpanded(orderNo: string) {
    setExpanded((current) => current.includes(orderNo)
      ? current.filter((value) => value !== orderNo)
      : [...current, orderNo]);
  }

  async function setBillingStatus(orderNo: string, status: BillingStatus) {
    setUpdating(orderNo);
    try {
      const { error } = await supabase.rpc("set_order_billing_status", {
        p_order_no: orderNo,
        p_status: status,
      });
      if (error) {
        toast("Could not update billing status: " + error.message);
        return;
      }
      await reload();
    } catch (error) {
      toast("Could not update billing status: " + (error instanceof Error ? error.message : String(error)));
    } finally {
      setUpdating(null);
    }
  }

  function confirmBillingStatusChange(orderNo: string, status: BillingStatus) {
    if (status === "billed" && !window.confirm(`Confirm that order ${orderNo} has been billed?`)) return;
    setBillingStatus(orderNo, status);
  }

  return (
    <div className="page-inner page-wide">
      <div style={{ display: "flex", alignItems: "center", justifyContent: "space-between", marginBottom: 14, flexWrap: "wrap", gap: 10 }}>
        <div>
          <div style={{ fontSize: 16, fontWeight: 600 }}>Billing</div>
          <div style={{ fontSize: 12.5, color: "var(--g600)", marginTop: 2 }}>
            Dispatched orders appear here as unbilled. Review their items and mark each order billed when complete.
          </div>
        </div>
        <button className="btn btn-sm" onClick={() => reload()}>
          <RefreshCw size={13} /> Refresh
        </button>
      </div>

      {!loading && !loadError && (
        <div className="billing-filter-row">
          <label htmlFor="billing-status-filter">Filter invoices</label>
          <select
            id="billing-status-filter"
            className="status-sel"
            value={statusFilter}
            onChange={(event) => {
              const value = event.target.value;
              setStatusFilter(value === "billed" || value === "unbilled" ? value : "all");
            }}
          >
            <option value="all">All invoices</option>
            <option value="unbilled">Unbilled</option>
            <option value="billed">Billed</option>
          </select>
        </div>
      )}

      {loading ? (
        <div className="empty-block">Loading dispatched orders...</div>
      ) : loadError ? (
        <div className="empty-block">
          <div className="t">Could not load billing orders</div>
          <div className="b">{loadError}</div>
        </div>
      ) : billingOrders.length === 0 ? (
        <div className="empty-block">
          <div className="t">No orders ready for billing</div>
          <div className="b">Orders appear after all items have been dispatched or cancelled.</div>
        </div>
      ) : filteredOrders.length === 0 ? (
        <div className="empty-block">
          <div className="t">No {statusFilter} invoices</div>
          <div className="b">Change the filter to view invoices with another billing status.</div>
        </div>
      ) : (
        <div className="billing-list">
          {filteredOrders.map((order) => {
            const isExpanded = expanded.includes(order.orderNo);
            return (
              <section className="card billing-card" key={order.orderNo}>
                <div className="billing-order-head">
                  <div>
                    <div className="ticket-id mono">{order.orderNo}</div>
                    <div className="ticket-title">{order.items[0].party}</div>
                    <div className="ticket-meta">
                      Dispatched {fmtDate(order.dispatchedAt)} · {order.items.length} {order.items.length === 1 ? "item" : "items"}
                    </div>
                  </div>
                  <div className="billing-actions">
                    <button className="btn btn-sm" onClick={() => toggleExpanded(order.orderNo)}>
                      {isExpanded ? <ChevronDown size={14} /> : <ChevronRight size={14} />}
                      {isExpanded ? "Hide items" : "View items"}
                    </button>
                    <label className="billing-status-field">
                      <span>Billing status</span>
                      <select
                        className="status-sel"
                        value={order.billingStatus}
                        disabled={updating === order.orderNo}
                        onChange={(event) => confirmBillingStatusChange(order.orderNo, event.target.value === "billed" ? "billed" : "unbilled")}
                      >
                        <option value="unbilled">Unbilled</option>
                        <option value="billed">Billed</option>
                      </select>
                    </label>
                  </div>
                </div>
                {isExpanded && (
                  <div className="ws-wrap billing-items">
                    <table className="ws-table billing-items-table">
                      <thead>
                        <tr><th>Order item</th><th>Door type</th><th>Design number</th><th>Quantity</th></tr>
                      </thead>
                      <tbody>
                        {order.items.map((item) => (
                          <tr key={item.id}>
                            <td>{orderLabel(item)}</td>
                            <td>{item.door_type || "—"}{item.coating_option ? ` · ${item.coating_option}` : ""}</td>
                            <td>{item.design_number || "—"}</td>
                            <td>{item.qty}</td>
                          </tr>
                        ))}
                      </tbody>
                    </table>
                  </div>
                )}
              </section>
            );
          })}
        </div>
      )}
    </div>
  );
}
