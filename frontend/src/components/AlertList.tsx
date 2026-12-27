/**
 * CachePilot - Open alerts, with repeats of the same alert shown as one entry
 */

import React from 'react';
import { Link } from 'react-router-dom';
import type { Alert } from '../api/types';
import { useResolveAlert } from '../hooks/useMonitoring';
import { formatDate } from '../utils/format';
import { StatusBadge, useFeedback } from './ui';

// Maintenance writes a new alert on every run while a problem lasts.
const groupAlerts = (alerts: Alert[]): Alert[][] => {
  const groups = new Map<string, Alert[]>();
  [...alerts]
    .sort((a, b) => b.timestamp.localeCompare(a.timestamp))
    .forEach((alert) => {
      const key = `${alert.tenant}|${alert.title}`;
      groups.set(key, [...(groups.get(key) || []), alert]);
    });
  return [...groups.values()];
};

const AlertList: React.FC<{ alerts: Alert[] }> = ({ alerts }) => {
  const resolveMutation = useResolveAlert();
  const { notify } = useFeedback();

  const resolve = async (group: Alert[]) => {
    try {
      await resolveMutation.mutateAsync(group.map((alert) => alert.id));
      notify(group.length > 1 ? `${group.length} alerts resolved` : 'Alert resolved');
    } catch (error) {
      notify((error as Error).message, 'error');
    }
  };

  return (
    <ul className="divide-y divide-gray-200">
      {groupAlerts(alerts).map((group) => {
        const latest = group[0];
        return (
          <li key={latest.id} className="flex flex-wrap items-center justify-between gap-3 py-3">
            <div className="min-w-0">
              <div className="flex flex-wrap items-center gap-2 text-sm">
                <StatusBadge status={latest.severity} />
                <span className="font-medium">{latest.message}</span>
              </div>
              <p className="text-xs text-gray-600 mt-1">
                {group.length > 1
                  ? `${group.length} times since ${formatDate(group[group.length - 1].timestamp)}, last ${formatDate(latest.timestamp)}`
                  : formatDate(latest.timestamp)}
              </p>
            </div>
            <div className="flex gap-2">
              {latest.tenant && (
                <Link className="btn" to={`/tenants/${latest.tenant}`}>Open tenant</Link>
              )}
              <button className="btn" disabled={resolveMutation.isPending} onClick={() => resolve(group)}>
                {group.length > 1 ? `Resolve all ${group.length}` : 'Resolve'}
              </button>
            </div>
          </li>
        );
      })}
    </ul>
  );
};

export default AlertList;
