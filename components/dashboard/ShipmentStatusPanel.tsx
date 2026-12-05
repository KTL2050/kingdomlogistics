import Link from "next/link";
import { ShipmentRow } from "@/components/dashboard/ShipmentRow";
import type { Shipment } from "@/types";

export function ShipmentStatusPanel({ shipments }: { shipments: Shipment[] }) {
  // Completed containers drop off the dashboard list — they stay on the
  // Shipments page (and the link below still counts every container).
  const visible = shipments.filter((s) => s.health !== "completed").slice(0, 5);

  return (
    <div className="flex h-full flex-col rounded-xl border border-border bg-surface">
      <div className="flex items-center justify-between border-b border-border px-4 py-3">
        <h2 className="text-[13.5px] font-semibold text-text-primary">
          Shipment status
        </h2>
        <Link
          href="/shipments"
          className="text-[12.5px] font-medium text-accent hover:underline"
        >
          View all
        </Link>
      </div>

      <div className="flex-1 overflow-y-auto">
        {visible.map((s) => (
          <ShipmentRow key={s.id} shipment={s} />
        ))}
        {visible.length === 0 && (
          <p className="py-10 text-center text-sm text-text-tertiary">No containers on the way.</p>
        )}
      </div>

      <div className="border-t border-border px-4 py-2.5 text-center">
        <Link
          href="/shipments"
          className="text-[12.5px] font-medium text-accent hover:underline"
        >
          View all shipments ({shipments.length})
        </Link>
      </div>
    </div>
  );
}
