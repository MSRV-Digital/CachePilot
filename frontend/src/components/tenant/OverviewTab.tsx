/**
 * CachePilot - Tenant usage and performance figures
 */

import React from 'react';
import { Link } from 'react-router-dom';
import type { Tenant } from '../../api/types';
import { formatMB, openPorts, parseMemory } from '../../utils/format';
import { Facts } from '../ui';

const count = (value?: string) => (Number(value) || 0).toLocaleString('en-US');

const OverviewTab: React.FC<{ tenant: Tenant }> = ({ tenant }) => {
  const used = parseMemory(tenant.memory_used || '');
  const percent = tenant.maxmemory ? Math.min(100, Math.round((used / (tenant.maxmemory * 1024 * 1024)) * 100)) : 0;
  const evicted = Number(tenant.evicted_keys) || 0;
  const running = tenant.status === 'running';

  return (
    <div className="space-y-6">
      {running ? (
        <section className="card">
          <div className="flex flex-wrap items-baseline justify-between gap-2">
            <h2 className="card-title">Memory</h2>
            <p className="text-sm tabular-nums">
              {tenant.memory_used} of {formatMB(tenant.maxmemory || 0)} ({percent}%)
            </p>
          </div>
          <div
            role="meter"
            aria-label="Memory used"
            aria-valuemin={0}
            aria-valuemax={100}
            aria-valuenow={percent}
            className="mt-3 h-2 rounded-full bg-gray-200 overflow-hidden"
          >
            <div className={`h-full ${percent >= 90 ? 'bg-status-warning' : 'bg-gray-900'}`} style={{ width: `${percent}%` }} />
          </div>
          {evicted > 0 && (
            <p className="text-sm text-gray-700 mt-3">
              Redis has dropped {count(tenant.evicted_keys)} keys since the last start to make room. That is normal for a cache.
              If the hit rate is low, <Link to="?tab=settings" className="underline">raise the memory limit</Link>.
            </p>
          )}
        </section>
      ) : (
        <p className="card text-sm">
          {tenant.status === 'stopped'
            ? 'This tenant is stopped, so there are no live figures. Start it to accept connections.'
            : 'The state of this tenant could not be read. Check its logs on the server.'}
        </p>
      )}

      <div className="grid md:grid-cols-2 gap-6 items-start">
        {running && (
          <section className="card">
            <h2 className="card-title mb-2">Performance</h2>
            <Facts
              items={[
                ['Hit rate', tenant.hit_rate || 'N/A'],
                ['Hits', count(tenant.keyspace_hits)],
                ['Misses', count(tenant.keyspace_misses)],
                ['Commands', count(tenant.total_commands)],
                ['Evicted keys', count(tenant.evicted_keys)],
              ]}
            />
          </section>
        )}
        <section className="card">
          <h2 className="card-title mb-2">Instance</h2>
          <Facts
            items={[
              ...openPorts(tenant).map((entry): [string, React.ReactNode] => [`${entry.label} port`, entry.port]),
              ['Storage', tenant.persistence_mode === 'memory-only' ? 'Memory only' : 'Persistent'],
              ...(running
                ? ([
                    ['Keys', count(tenant.keys)],
                    ['Connected clients', count(tenant.clients)],
                    ['Memory peak', tenant.memory_peak],
                  ] as [string, React.ReactNode][])
                : []),
              ['Container limit', formatMB(tenant.docker_limit || 0)],
            ]}
          />
        </section>
      </div>
    </div>
  );
};

export default OverviewTab;
