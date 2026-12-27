/**
 * CachePilot - Dashboard Component
 * 
 * Main dashboard displaying system overview, statistics, and quick actions.
 * 
 * @author Patrick Schlesinger <cachepilot@msrv-digital.de>
 * @company MSRV Digital
 * @version 2.1.2-Beta
 * @license MIT
 * 
 * Copyright (c) 2025 Patrick Schlesinger, MSRV Digital
 */

import React from 'react';
import { Link } from 'react-router-dom';
import { AlertTriangle, CheckCircle, Plus } from 'lucide-react';
import { useAlerts, useMonitoring } from '../hooks/useMonitoring';
import { useTenants } from '../hooks/useTenants';
import { formatBytes } from '../utils/format';
import AlertList from './AlertList';
import TenantTable from './TenantTable';
import { LoadError, Loading, PageHeader, Stale } from './ui';

const Figure: React.FC<{ label: string; value: React.ReactNode; tone?: string }> = ({ label, value, tone = '' }) => (
  <div className="card">
    <div className="text-sm text-gray-600">{label}</div>
    <div className={`text-3xl font-semibold tabular-nums mt-1 ${tone}`}>{value}</div>
  </div>
);

const Dashboard: React.FC = () => {
  const { health, stats, isLoading, error, refetch } = useMonitoring();
  const { tenants, isLoading: tenantsLoading, error: tenantsError, refetch: refetchTenants } = useTenants();
  const { alerts, isLoading: alertsLoading, error: alertsError } = useAlerts({ resolved: false });

  const stopped = health ? health.total_tenants - health.running_tenants : 0;
  const problems = [
    ...(stopped ? [`${stopped} ${stopped === 1 ? 'tenant is' : 'tenants are'} stopped`] : []),
    ...(health?.issues || []),
    ...(alertsError ? [`Could not load alerts: ${alertsError.message}`] : []),
  ];
  if (health && health.status !== 'healthy' && !health.issues?.length) problems.push(`Server status is ${health.status}`);
  const allClear = health?.status === 'healthy' && !error && !alertsLoading && !alerts.length && !problems.length;

  return (
    <div className="space-y-6">
      <PageHeader title="Dashboard" subtitle="Tenants and problems on this server">
        <Link to="/tenants/new" className="btn-primary">
          <Plus aria-hidden className="w-4 h-4" />
          New Tenant
        </Link>
      </PageHeader>

      {isLoading ? (
        <Loading label="Loading server status..." />
      ) : (
        <>
          {error && <LoadError what="the server status" error={error} onRetry={refetch} />}
          {health && (
            <div className="grid grid-cols-2 lg:grid-cols-4 gap-4">
              <Figure label="Tenants" value={health.total_tenants} />
              <Figure label="Running" value={health.running_tenants} />
              <Figure label="Stopped" value={stopped} tone={stopped ? 'text-status-stopped' : ''} />
              <Figure label="Memory used" value={stats ? formatBytes(stats.total_memory_used) : 'Unknown'} />
            </div>
          )}

          {allClear && (
            <div className="card flex items-center gap-3 text-sm">
              <CheckCircle aria-hidden className="w-5 h-5 text-status-running" />
              Everything is running. No open alerts.
            </div>
          )}

          {(problems.length > 0 || alerts.length > 0) && (
            <section className="card">
              <div className="flex items-center justify-between gap-4 mb-2">
                <h2 className="card-title">Needs attention</h2>
                <Link to="/health" className="text-sm underline">System health</Link>
              </div>
              {problems.map((text) => (
                <p key={text} className="flex items-center gap-2 text-sm py-2">
                  <AlertTriangle aria-hidden className="w-4 h-4 shrink-0 text-status-warning" />
                  {text}
                </p>
              ))}
              <AlertList alerts={alerts} />
            </section>
          )}
        </>
      )}

      <section className="space-y-3">
        <h2 className="card-title">Tenants</h2>
        {tenantsLoading ? (
          <Loading label="Loading tenants..." />
        ) : tenantsError && !tenants.length ? (
          <LoadError what="the tenants" error={tenantsError} onRetry={refetchTenants} />
        ) : tenants.length ? (
          <>
            <Stale error={tenantsError} />
            <TenantTable tenants={tenants} />
          </>
        ) : (
          <p className="card text-sm text-gray-600">No tenants yet. Create the first one with New Tenant.</p>
        )}
      </section>
    </div>
  );
};

export default Dashboard;
