/**
 * CachePilot - Tenant Detail Component
 * 
 * Detailed view of a Redis tenant with statistics, actions, and handover information.
 * 
 * @author Patrick Schlesinger <cachepilot@msrv-digital.de>
 * @company MSRV Digital
 * @version 2.1.2-Beta
 * @license MIT
 * 
 * Copyright (c) 2025 Patrick Schlesinger, MSRV Digital
 */

import React from 'react';
import { Link, useParams, useSearchParams } from 'react-router-dom';
import { ArrowLeft, Play, RotateCw, Square } from 'lucide-react';
import { useRestartTenant, useStartTenant, useStopTenant, useTenant } from '../hooks/useTenants';
import { formatUptime, SECURITY_MODE_LABELS } from '../utils/format';
import BackupsTab from './tenant/BackupsTab';
import ConnectionTab from './tenant/ConnectionTab';
import InsightTab from './tenant/InsightTab';
import OverviewTab from './tenant/OverviewTab';
import SettingsTab from './tenant/SettingsTab';
import { LoadError, Loading, PageHeader, Stale, StatusBadge, useFeedback } from './ui';

const TABS = [
  { id: 'overview', label: 'Overview', Tab: OverviewTab },
  { id: 'connection', label: 'Connection', Tab: ConnectionTab },
  { id: 'backups', label: 'Backups', Tab: BackupsTab },
  { id: 'insight', label: 'RedisInsight', Tab: InsightTab },
  { id: 'settings', label: 'Settings', Tab: SettingsTab },
];

const TenantDetail: React.FC = () => {
  const { name = '' } = useParams<{ name: string }>();
  const [params] = useSearchParams();
  const { notify, confirm } = useFeedback();
  const { tenant, isLoading, error, refetch } = useTenant(name);
  const start = useStartTenant();
  const stop = useStopTenant();
  const restart = useRestartTenant();

  const back = (
    <Link to="/tenants" className="inline-flex items-center gap-2 text-sm text-gray-600 hover:text-gray-900">
      <ArrowLeft aria-hidden className="w-4 h-4" />
      Back to Tenants
    </Link>
  );

  if (isLoading) return <Loading label="Loading tenant..." />;

  if (!tenant) {
    return (
      <div className="space-y-6">
        {back}
        <PageHeader title={name} />
        <LoadError what={`tenant ${name}`} error={error || new Error('Tenant not found')} onRetry={refetch} />
      </div>
    );
  }

  const busy = start.isPending || stop.isPending || restart.isPending;
  const run = async (mutation: typeof start, message: string) => {
    try {
      await mutation.mutateAsync(name);
      notify(message);
    } catch (err) {
      notify((err as Error).message, 'error');
    }
  };

  const handleStop = async () => {
    const ok = await confirm({
      title: `Stop ${name}?`,
      body: (
        <>
          <p>Applications lose their connection until you start it again.</p>
          {tenant.persistence_mode === 'memory-only' && (
            <p className="font-medium">This tenant keeps data in memory only. Stopping it deletes all keys.</p>
          )}
        </>
      ),
      action: 'Stop tenant',
      danger: true,
    });
    if (ok) await run(stop, 'Tenant stopped successfully');
  };

  const handleRestart = async () => {
    const ok = await confirm({
      title: `Restart ${name}?`,
      body: <p>Applications lose their connection for a moment. Data is kept.</p>,
      action: 'Restart tenant',
    });
    if (ok) await run(restart, 'Tenant restarted successfully');
  };

  const active = TABS.find((tab) => tab.id === params.get('tab')) || TABS[0];

  return (
    <div className="space-y-6">
      {back}
      <PageHeader
        title={tenant.tenant}
        subtitle={
          <div className="flex flex-wrap items-center gap-x-3 gap-y-1">
            <StatusBadge status={tenant.status} />
            {tenant.status === 'running' && <span>Up {formatUptime(tenant.uptime_seconds || 0)}</span>}
            <span>{SECURITY_MODE_LABELS[tenant.security_mode || 'tls-only']}</span>
          </div>
        }
      >
        {tenant.status !== 'running' && (
          <button className="btn-primary" disabled={busy} onClick={() => run(start, 'Tenant started successfully')}>
            <Play aria-hidden className="w-4 h-4" />
            {start.isPending ? 'Starting...' : 'Start'}
          </button>
        )}
        {tenant.status !== 'stopped' && (
          <>
            <button className="btn" disabled={busy} onClick={handleRestart}>
              <RotateCw aria-hidden className="w-4 h-4" />
              {restart.isPending ? 'Restarting...' : 'Restart'}
            </button>
            <button className="btn" disabled={busy} onClick={handleStop}>
              <Square aria-hidden className="w-4 h-4" />
              {stop.isPending ? 'Stopping...' : 'Stop'}
            </button>
          </>
        )}
      </PageHeader>

      <Stale error={error} />

      <nav aria-label="Tenant" className="flex gap-x-3 sm:gap-x-6 flex-wrap border-b text-sm">
        {TABS.map((tab) => (
          <Link
            key={tab.id}
            to={`?tab=${tab.id}`}
            replace
            aria-current={tab === active ? 'page' : undefined}
            className={`whitespace-nowrap border-b-2 pb-2.5 ${
              tab === active ? 'border-gray-900 font-medium' : 'border-transparent text-gray-600 hover:text-gray-900'
            }`}
          >
            {tab.label}
          </Link>
        ))}
      </nav>

      <active.Tab key={name} tenant={tenant} />
    </div>
  );
};

export default TenantDetail;
