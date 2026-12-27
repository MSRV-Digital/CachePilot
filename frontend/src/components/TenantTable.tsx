/**
 * CachePilot - Table of tenants, used by the dashboard and the tenant list
 */

import React from 'react';
import { Link } from 'react-router-dom';
import type { Tenant } from '../api/types';
import { openPorts, SECURITY_MODE_LABELS } from '../utils/format';
import { StatusBadge } from './ui';

const TenantTable: React.FC<{ tenants: Tenant[] }> = ({ tenants }) => (
  <div className="rounded-lg border bg-white overflow-x-auto">
    <table className="table">
      <thead>
        <tr>
          <th>Name</th>
          <th>Status</th>
          <th>Port</th>
          <th className="hidden sm:table-cell">Security</th>
        </tr>
      </thead>
      <tbody>
        {tenants.map((tenant) => (
          // The link covers the whole row, so the row works with mouse and keyboard.
          <tr key={tenant.tenant} className="relative hover:bg-gray-50">
            <td>
              <Link to={`/tenants/${tenant.tenant}`} className="font-medium after:absolute after:inset-0 hover:underline">
                {tenant.tenant}
              </Link>
            </td>
            <td><StatusBadge status={tenant.status} /></td>
            <td className="font-mono text-xs">{openPorts(tenant).map((entry) => entry.port).join(', ')}</td>
            <td className="hidden sm:table-cell text-gray-600">
              {SECURITY_MODE_LABELS[tenant.security_mode || 'tls-only']}
            </td>
          </tr>
        ))}
      </tbody>
    </table>
  </div>
);

export default TenantTable;
