/**
 * CachePilot - RedisInsight access for a tenant
 */

import React, { useState } from 'react';
import { ExternalLink, Eye, EyeOff } from 'lucide-react';
import type { Tenant } from '../../api/types';
import { useDisableRedisInsight, useEnableRedisInsight, useRedisInsightStatus } from '../../hooks/useRedisInsight';
import { CopyField, LoadError, Loading, StatusBadge, useFeedback } from '../ui';

const InsightTab: React.FC<{ tenant: Tenant }> = ({ tenant }) => {
  const name = tenant.tenant;
  const { notify, confirm } = useFeedback();
  const { data, isLoading, error, refetch } = useRedisInsightStatus(name);
  const enable = useEnableRedisInsight();
  const disable = useDisableRedisInsight();
  const [shown, setShown] = useState(false);
  const insight = data?.redisinsight;

  const run = async (mutation: typeof enable, message: string) => {
    try {
      await mutation.mutateAsync(name);
      notify(message);
    } catch (err) {
      notify((err as Error).message, 'error');
    }
  };

  const handleDisable = async () => {
    const ok = await confirm({
      title: 'Disable RedisInsight?',
      body: <p>Its address and login stop working. The Redis data stays as it is.</p>,
      action: 'Disable RedisInsight',
    });
    if (ok) await run(disable as typeof enable, 'RedisInsight disabled successfully');
  };

  if (isLoading) return <Loading label="Loading RedisInsight status..." />;
  if (error) return <LoadError what="the RedisInsight status" error={error} onRetry={refetch} />;

  if (!insight?.enabled) {
    return (
      <div className="card text-center py-10">
        <p className="font-medium">RedisInsight is off</p>
        <p className="text-sm text-gray-600 mt-1 mb-4">
          Browse and edit the keys of this tenant in the browser. It opens a password-protected page on the public address of this server.
        </p>
        <button className="btn-primary" disabled={enable.isPending || tenant.status !== 'running'} onClick={() => run(enable, 'RedisInsight enabled successfully')}>
          {enable.isPending ? 'Enabling...' : 'Enable RedisInsight'}
        </button>
        {tenant.status !== 'running' && <p className="hint">Start the tenant first.</p>}
      </div>
    );
  }

  return (
    <div className="space-y-6">
      <section className="card space-y-4">
        <div className="flex flex-wrap items-center justify-between gap-3">
          <div className="flex items-center gap-3">
            <h2 className="card-title">Access RedisInsight</h2>
            <StatusBadge status={insight.status || 'unknown'} />
          </div>
          <div className="flex gap-2">
            {insight.public_url && (
              <a className="btn-primary" href={insight.public_url} target="_blank" rel="noopener noreferrer">
                <ExternalLink aria-hidden className="w-4 h-4" />
                Open
              </a>
            )}
            <button className="btn" disabled={disable.isPending} onClick={handleDisable}>
              {disable.isPending ? 'Disabling...' : 'Disable'}
            </button>
          </div>
        </div>
        {insight.public_url && <CopyField label="Public URL" value={insight.public_url} />}
        {insight.internal_url && <CopyField label="Internal URL" value={insight.internal_url} />}
        <p className="text-sm text-gray-600">
          The browser shows a certificate warning because the certificate is self-signed.
          {tenant.security_mode === 'plain-only' && ' RedisInsight connects to this tenant without encryption, inside the server.'}
        </p>
      </section>

      {insight.username && insight.password && (
        <section className="card space-y-4">
          <div className="flex items-center justify-between">
            <h2 className="card-title">Login</h2>
            <button className="btn" onClick={() => setShown(!shown)}>
              {shown ? <EyeOff aria-hidden className="w-4 h-4" /> : <Eye aria-hidden className="w-4 h-4" />}
              {shown ? 'Hide login' : 'Show login'}
            </button>
          </div>
          {shown && (
            <>
              <CopyField label="Username" value={insight.username} />
              <CopyField label="Password" value={insight.password} />
            </>
          )}
        </section>
      )}
    </div>
  );
};

export default InsightTab;
