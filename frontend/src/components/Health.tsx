/**
 * CachePilot - Health Component
 * 
 * System health monitoring display with service status and alerts.
 * 
 * @author Patrick Schlesinger <cachepilot@msrv-digital.de>
 * @company MSRV Digital
 * @version 2.1.2-Beta
 * @license MIT
 * 
 * Copyright (c) 2025 Patrick Schlesinger, MSRV Digital
 */

import React from 'react';
import { AlertTriangle, CheckCircle, RefreshCw } from 'lucide-react';
import { useAlerts, useMonitoring } from '../hooks/useMonitoring';
import { formatBytes } from '../utils/format';
import AlertList from './AlertList';
import { Facts, LoadError, Loading, PageHeader, StatusBadge } from './ui';

const SERVICES = [
  { key: 'docker', label: 'Docker' },
  { key: 'disk_space', label: 'Disk space' },
  { key: 'certificates', label: 'Certificates' },
];

const Health: React.FC = () => {
  const { health, stats, isLoading, error, refetch } = useMonitoring();
  const { alerts, isLoading: alertsLoading, error: alertsError, refetch: refetchAlerts } = useAlerts({ resolved: false });

  return (
    <div className="space-y-6">
      <PageHeader title="System Health" subtitle="Server services, memory and open alerts">
        <button className="btn" onClick={() => { refetch(); refetchAlerts(); }}>
          <RefreshCw aria-hidden className="w-4 h-4" />
          Refresh
        </button>
      </PageHeader>

      {isLoading && <Loading label="Loading health data..." />}
      {error && <LoadError what="all health data" error={error} onRetry={refetch} />}

      {health && (
        <div className="grid md:grid-cols-2 gap-6 items-start">
          <section className="card">
            <div className="flex items-center justify-between mb-2">
              <h2 className="card-title">Overall Status</h2>
              <StatusBadge status={health.status} />
            </div>
            <Facts items={SERVICES.map((service) => [service.label, <StatusBadge status={health.services[service.key] || 'unknown'} />])} />
          </section>

          <section className="card">
            <h2 className="card-title mb-2">Tenants</h2>
            <Facts
              items={[
                ['Total', health.total_tenants],
                ['Running', health.running_tenants],
                ['Stopped', health.total_tenants - health.running_tenants],
                ['Total Memory Used', stats ? formatBytes(stats.total_memory_used) : 'Unknown'],
              ]}
            />
          </section>
        </div>
      )}

      {!!health?.issues?.length && (
        <section className="card">
          <h2 className="card-title mb-2">Issues</h2>
          {health.issues.map((issue) => (
            <p key={issue} className="flex items-center gap-2 text-sm py-1.5">
              <AlertTriangle aria-hidden className="w-4 h-4 shrink-0 text-status-warning" />
              {issue}
            </p>
          ))}
        </section>
      )}

      <section className="card">
        <h2 className="card-title mb-2">Open alerts</h2>
        {alertsError ? (
          <p className="text-sm text-status-stopped">Could not load alerts: {alertsError.message}</p>
        ) : alertsLoading ? (
          <Loading label="Loading alerts..." />
        ) : alerts.length ? (
          <AlertList alerts={alerts} />
        ) : (
          <p className="flex items-center gap-2 text-sm">
            <CheckCircle aria-hidden className="w-4 h-4 text-status-running" />
            No open alerts
          </p>
        )}
      </section>
    </div>
  );
};

export default Health;
