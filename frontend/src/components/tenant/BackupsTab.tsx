/**
 * CachePilot - Tenant backups
 */

import React from 'react';
import { Plus } from 'lucide-react';
import type { Tenant } from '../../api/types';
import { useCreateBackup, useDeleteBackup, useListBackups, useRestoreBackup } from '../../hooks/useMonitoring';
import { backupTime } from '../../utils/format';
import { LoadError, Loading, useFeedback } from '../ui';

const BackupsTab: React.FC<{ tenant: Tenant }> = ({ tenant }) => {
  const name = tenant.tenant;
  const { notify, confirm } = useFeedback();
  const { data: backups = [], isLoading, error, refetch } = useListBackups(name);
  const create = useCreateBackup();
  const remove = useDeleteBackup();
  const restore = useRestoreBackup();
  const busy = create.isPending || remove.isPending || restore.isPending;

  const run = async (action: () => Promise<void>, message: string) => {
    try {
      await action();
      notify(message);
    } catch (err) {
      notify((err as Error).message, 'error');
    }
  };

  const handleRestore = async (file: string) => {
    const ok = await confirm({
      title: `Restore the backup from ${backupTime(file)}?`,
      body: (
        <>
          <p>This replaces all current data in {name} and restarts it.</p>
          <p>The password, ports and limits also go back to their state at that time.</p>
        </>
      ),
      action: 'Restore backup',
      danger: true,
    });
    if (ok) await run(() => restore.mutateAsync({ tenant: name, backupFile: file }), 'Backup restored successfully');
  };

  const handleDelete = async (file: string) => {
    const ok = await confirm({
      title: `Delete the backup from ${backupTime(file)}?`,
      body: <p>The file is removed from the server. You cannot undo this.</p>,
      action: 'Delete backup',
      danger: true,
    });
    if (ok) await run(() => remove.mutateAsync({ tenantName: name, backupFile: file }), 'Backup deleted successfully');
  };

  return (
    <section className="space-y-4">
      <div className="flex flex-wrap items-center justify-between gap-3">
        <p className="text-sm text-gray-600">
          {backups.length > 0 && `${backups.length} backups, newest first. Times are server time.`}
        </p>
        <button className="btn-primary" disabled={busy} onClick={() => run(() => create.mutateAsync(name), 'Backup created successfully')}>
          <Plus aria-hidden className="w-4 h-4" />
          {create.isPending ? 'Creating...' : 'Create Backup'}
        </button>
      </div>

      {restore.isPending && <p role="status" className="card text-sm">Restoring the backup. This can take a minute.</p>}

      {isLoading ? (
        <Loading label="Loading backups..." />
      ) : error ? (
        <LoadError what="the backups" error={error} onRetry={refetch} />
      ) : backups.length === 0 ? (
        <p className="card text-center text-sm py-10">No backups yet.</p>
      ) : (
        <div className="rounded-lg border bg-white overflow-x-auto">
          <table className="table">
            <thead>
              <tr>
                <th>Created</th>
                <th className="hidden sm:table-cell">Size</th>
                <th><span className="sr-only">Actions</span></th>
              </tr>
            </thead>
            <tbody>
              {backups.map((backup) => (
                <tr key={backup.file} title={backup.file}>
                  <td className="tabular-nums whitespace-nowrap">{backupTime(backup.file)}</td>
                  <td className="hidden sm:table-cell tabular-nums text-gray-600">{backup.size}</td>
                  <td>
                    <div className="flex justify-end gap-2">
                      <button className="btn" disabled={busy} onClick={() => handleRestore(backup.file)}>Restore</button>
                      <button className="btn-danger" disabled={busy} onClick={() => handleDelete(backup.file)}>Delete</button>
                    </div>
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </section>
  );
};

export default BackupsTab;
