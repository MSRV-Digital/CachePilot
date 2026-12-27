/**
 * CachePilot - Tenant List Component
 * 
 * Overview table of all Redis tenant instances with status and actions.
 * 
 * @author Patrick Schlesinger <cachepilot@msrv-digital.de>
 * @company MSRV Digital
 * @version 2.1.2-Beta
 * @license MIT
 * 
 * Copyright (c) 2025 Patrick Schlesinger, MSRV Digital
 */

import React, { useState } from 'react';
import { Link } from 'react-router-dom';
import { Plus } from 'lucide-react';
import { useTenants } from '../hooks/useTenants';
import { openPorts } from '../utils/format';
import TenantTable from './TenantTable';
import { LoadError, Loading, PageHeader, Stale } from './ui';

const TenantList: React.FC = () => {
  const { tenants, isLoading, error, refetch } = useTenants();
  const [search, setSearch] = useState('');
  const [status, setStatus] = useState('');

  const query = search.trim().toLowerCase();
  const shown = tenants.filter(
    (tenant) =>
      (!status || tenant.status === status) &&
      (tenant.tenant.includes(query) || openPorts(tenant).some((entry) => String(entry.port).includes(query))),
  );

  return (
    <div className="space-y-6">
      <PageHeader title="Tenants" subtitle={tenants.length ? `${tenants.length} tenant(s) total` : undefined}>
        <Link to="/tenants/new" className="btn-primary">
          <Plus aria-hidden className="w-4 h-4" />
          New Tenant
        </Link>
      </PageHeader>

      {isLoading ? (
        <Loading label="Loading tenants..." />
      ) : error && !tenants.length ? (
        <LoadError what="the tenants" error={error} onRetry={refetch} />
      ) : tenants.length === 0 ? (
        <div className="card text-center py-12">
          <p className="font-medium">No tenants yet</p>
          <p className="text-sm text-gray-600 mt-1 mb-4">Each tenant is its own Redis instance with its own password.</p>
          <Link to="/tenants/new" className="btn-primary">Create the first tenant</Link>
        </div>
      ) : (
        <>
          <Stale error={error} />
          <div className="flex flex-wrap gap-3">
            <input
              type="search"
              aria-label="Search tenants by name or port"
              placeholder="Search by name or port"
              className="input sm:max-w-xs"
              value={search}
              onChange={(e) => setSearch(e.target.value)}
            />
            <select aria-label="Filter by status" className="input w-auto" value={status} onChange={(e) => setStatus(e.target.value)}>
              <option value="">All statuses</option>
              <option value="running">Running</option>
              <option value="stopped">Stopped</option>
            </select>
          </div>
          {shown.length ? (
            <TenantTable tenants={shown} />
          ) : (
            <div className="card text-center text-sm">
              <p className="mb-3">No tenant matches this search.</p>
              <button className="btn" onClick={() => { setSearch(''); setStatus(''); }}>Clear search</button>
            </div>
          )}
        </>
      )}
    </div>
  );
};

export default TenantList;
