/**
 * CachePilot - Create Tenant Component
 * 
 * Form for creating new Redis tenant instances with validation.
 * 
 * @author Patrick Schlesinger <cachepilot@msrv-digital.de>
 * @company MSRV Digital
 * @version 2.1.2-Beta
 * @license MIT
 * 
 * Copyright (c) 2025 Patrick Schlesinger, MSRV Digital
 */

import React, { useState } from 'react';
import { Link, useNavigate } from 'react-router-dom';
import { useCreateTenant } from '../hooks/useTenants';
import type { PersistenceMode, SecurityMode } from '../api/types';
import MemoryFields, { checkMemory, MemoryErrors } from './MemoryFields';
import { PageHeader, useFeedback } from './ui';

const SECURITY_HINTS: Record<SecurityMode, string> = {
  'tls-only': 'Encrypted. Clients need the CA certificate.',
  'dual-mode': 'Two ports: one encrypted, one plain text. Useful while clients move to TLS.',
  'plain-only': 'Not encrypted, only protected by the password. Use it on private networks only.',
};

const PERSISTENCE_HINTS: Record<PersistenceMode, string> = {
  'memory-only': 'Fastest, 1-5 ms. Data is lost when the tenant stops. Good for caches.',
  persistent: 'Data is written to disk and survives a stop. Slower, 100-200 ms.',
};

const checkName = (name: string): string | undefined => {
  if (!name.trim()) return 'Tenant name is required';
  if (name.length < 3 || name.length > 63) return 'Tenant name must be 3-63 characters long';
  if (!/^[a-z][a-z0-9-]*[a-z0-9]$/.test(name) || name.includes('--')) {
    return 'Use lowercase letters, numbers and single hyphens, starting with a letter';
  }
};

const CreateTenant: React.FC = () => {
  const navigate = useNavigate();
  const { notify } = useFeedback();
  const createMutation = useCreateTenant();
  const [name, setName] = useState('');
  const [memory, setMemory] = useState({ max: '256', docker: '512' });
  const [security, setSecurity] = useState<SecurityMode>('tls-only');
  const [persistence, setPersistence] = useState<PersistenceMode>('memory-only');
  const [errors, setErrors] = useState<MemoryErrors & { name?: string }>({});

  const handleSubmit = async (e: React.FormEvent) => {
    e.preventDefault();
    const found = { name: checkName(name), ...checkMemory(memory) };
    setErrors(found);
    const firstBad = found.name ? 'tenant_name' : found.max ? 'maxmemory_mb' : found.docker ? 'docker_limit_mb' : null;
    if (firstBad) {
      document.getElementById(firstBad)?.focus();
      return;
    }

    try {
      await createMutation.mutateAsync({
        tenant_name: name,
        maxmemory_mb: Number(memory.max),
        docker_limit_mb: Number(memory.docker),
        security_mode: security,
        persistence_mode: persistence,
      });
      notify(`Tenant ${name} created. Its credentials are on this page.`);
      navigate(`/tenants/${name}?tab=connection`);
    } catch {
      // Shown below the form
    }
  };

  return (
    <div className="space-y-6 max-w-2xl">
      <PageHeader title="Create Tenant" subtitle="A new Redis instance with its own port and a generated password" />

      <form onSubmit={handleSubmit} noValidate className="card space-y-6">
        <div>
          <label htmlFor="tenant_name" className="label">Name</label>
          <input
            id="tenant_name"
            className="input"
            value={name}
            onChange={(e) => setName(e.target.value.toLowerCase())}
            aria-invalid={!!errors.name}
            aria-describedby="tenant_name-hint"
            autoComplete="off"
            autoFocus
          />
          {errors.name ? (
            <p id="tenant_name-hint" role="alert" className="field-error">{errors.name}</p>
          ) : (
            <p id="tenant_name-hint" className="hint">Lowercase letters, numbers and hyphens. It cannot be changed later.</p>
          )}
        </div>

        <MemoryFields memory={memory} errors={errors} onChange={setMemory} />

        <div>
          <label htmlFor="security_mode" className="label">Security</label>
          <select
            id="security_mode"
            className="input"
            value={security}
            onChange={(e) => setSecurity(e.target.value as SecurityMode)}
            aria-describedby="security_mode-hint"
          >
            <option value="tls-only">TLS only (recommended)</option>
            <option value="dual-mode">TLS and plain text</option>
            <option value="plain-only">Plain text only</option>
          </select>
          <p id="security_mode-hint" className="hint">{SECURITY_HINTS[security]} You can change this later.</p>
        </div>

        <div>
          <label htmlFor="persistence_mode" className="label">Storage</label>
          <select
            id="persistence_mode"
            className="input"
            value={persistence}
            onChange={(e) => setPersistence(e.target.value as PersistenceMode)}
            aria-describedby="persistence_mode-hint"
          >
            <option value="memory-only">Memory only (recommended for caches)</option>
            <option value="persistent">Persistent</option>
          </select>
          <p id="persistence_mode-hint" className="hint">{PERSISTENCE_HINTS[persistence]} This cannot be changed later.</p>
        </div>

        {createMutation.error && (
          <p role="alert" className="rounded-md bg-red-50 p-3 text-sm text-status-stopped whitespace-pre-line">
            {createMutation.error.message}
          </p>
        )}

        <div className="flex items-center gap-2">
          <button type="submit" disabled={createMutation.isPending} className="btn-primary">
            {createMutation.isPending ? 'Creating, this can take a minute...' : 'Create Tenant'}
          </button>
          <Link to="/tenants" className="btn">Cancel</Link>
        </div>
      </form>
    </div>
  );
};

export default CreateTenant;
