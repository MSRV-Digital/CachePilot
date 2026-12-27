/**
 * CachePilot - Tenant limits, security, password and deletion
 */

import React, { useState } from 'react';
import { useNavigate } from 'react-router-dom';
import type { SecurityMode, Tenant } from '../../api/types';
import { useChangeSecurityMode, useDeleteTenant, useRotatePassword, useUpdateTenant } from '../../hooks/useTenants';
import { SECURITY_MODE_LABELS } from '../../utils/format';
import MemoryFields, { checkMemory, MemoryErrors } from '../MemoryFields';
import { CopyField, useFeedback } from '../ui';

const SettingsTab: React.FC<{ tenant: Tenant }> = ({ tenant }) => {
  const name = tenant.tenant;
  const mode = tenant.security_mode || 'tls-only';
  const navigate = useNavigate();
  const { notify, confirm } = useFeedback();
  const update = useUpdateTenant();
  const changeMode = useChangeSecurityMode();
  const rotate = useRotatePassword();
  const remove = useDeleteTenant();
  const [memory, setMemory] = useState({ max: String(tenant.maxmemory), docker: String(tenant.docker_limit) });
  const [memoryErrors, setMemoryErrors] = useState<MemoryErrors>({});
  const [nextMode, setNextMode] = useState<SecurityMode>(mode);
  const running = tenant.status === 'running';
  const applyLabel = running ? 'Change and restart' : 'Change';
  const busy = update.isPending || changeMode.isPending || rotate.isPending || remove.isPending;
  const memoryChanged = Number(memory.max) !== tenant.maxmemory || Number(memory.docker) !== tenant.docker_limit;

  const attempt = async (action: () => Promise<unknown>, message: string) => {
    try {
      await action();
      notify(message);
      return true;
    } catch (err) {
      notify((err as Error).message, 'error');
      return false;
    }
  };

  const saveMemory = async (e: React.FormEvent) => {
    e.preventDefault();
    const errors = checkMemory(memory);
    setMemoryErrors(errors);
    if (errors.max || errors.docker) return;
    const ok = await confirm({
      title: 'Change memory limits?',
      body: (
        <p>
          {running
            ? `${name} restarts to apply them. Data is kept, but applications lose their connection for a moment.`
            : 'They apply the next time the tenant starts.'}
        </p>
      ),
      action: applyLabel,
    });
    if (!ok) return;
    await attempt(
      () => update.mutateAsync({ name, data: { maxmemory_mb: Number(memory.max), docker_limit_mb: Number(memory.docker) } }),
      'Memory limits changed',
    );
  };

  const saveMode = async (e: React.FormEvent) => {
    e.preventDefault();
    const ok = await confirm({
      title: `Change security to ${SECURITY_MODE_LABELS[nextMode]}?`,
      body: (
        <>
          <p>{running ? `${name} restarts and can get a new port. Data is kept.` : 'It applies at the next start. The port can change.'}</p>
          <p>Applications that use a port you turn off stop working until you update their settings.</p>
        </>
      ),
      action: applyLabel,
    });
    if (ok) await attempt(() => changeMode.mutateAsync({ name, mode: nextMode }), `Security mode changed to ${nextMode}`);
  };

  const handleRotate = async () => {
    const ok = await confirm({
      title: 'Create a new password?',
      body: <p>The current password stops working at once. Every application that uses {name} needs the new one.</p>,
      action: 'Create new password',
      danger: true,
    });
    if (ok) await attempt(() => rotate.mutateAsync(name), 'Password changed');
  };

  const handleDelete = async () => {
    const ok = await confirm({
      title: `Delete ${name}?`,
      body: (
        <>
          <p>This stops the instance and removes its data, password and certificates. You cannot undo this.</p>
          <p>Existing backup files stay on the server. No new backup is made.</p>
        </>
      ),
      action: 'Delete tenant',
      danger: true,
      typeToConfirm: name,
    });
    if (ok && (await attempt(() => remove.mutateAsync({ name, force: true }), `Tenant ${name} deleted`))) {
      navigate('/tenants');
    }
  };

  return (
    <div className="space-y-6 max-w-2xl">
      <form onSubmit={saveMemory} noValidate className="card space-y-4">
        <h2 className="card-title">Memory limits</h2>
        <MemoryFields memory={memory} errors={memoryErrors} onChange={setMemory} />
        <button type="submit" className="btn-primary" disabled={busy || !memoryChanged}>
          {update.isPending ? 'Saving...' : 'Save limits'}
        </button>
      </form>

      <form onSubmit={saveMode} className="card">
        <h2 className="card-title mb-3">Security</h2>
        <label htmlFor="change-security-mode" className="label">Connections</label>
        <select
          id="change-security-mode"
          className="input"
          value={nextMode}
          disabled={busy}
          onChange={(e) => setNextMode(e.target.value as SecurityMode)}
        >
          {Object.entries(SECURITY_MODE_LABELS).map(([value, label]) => (
            <option key={value} value={value}>{label}</option>
          ))}
        </select>
        <button type="submit" className="btn-primary mt-4" disabled={busy || nextMode === mode}>
          {changeMode.isPending ? 'Changing, this can take a minute...' : 'Change security'}
        </button>
      </form>

      <section className="card space-y-3">
        <h2 className="card-title">Password</h2>
        {rotate.data ? (
          <>
            <CopyField label="New password" value={rotate.data} />
            <p className="text-sm text-gray-600">You can also find it in the Connection tab.</p>
          </>
        ) : (
          <>
            <p className="text-sm text-gray-600">Replace the password, for example after it was shared by mistake.</p>
            <button className="btn" disabled={busy} onClick={handleRotate}>
              {rotate.isPending ? 'Creating...' : 'Create new password'}
            </button>
          </>
        )}
      </section>

      <section className="card space-y-3">
        <h2 className="card-title">Delete tenant</h2>
        <p className="text-sm text-gray-600">Removes the instance and all its data for good.</p>
        <button className="btn-danger" disabled={busy} onClick={handleDelete}>
          {remove.isPending ? 'Deleting...' : 'Delete'}
        </button>
      </section>
    </div>
  );
};

export default SettingsTab;
