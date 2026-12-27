/**
 * CachePilot - Tenant credentials and WordPress configuration
 */

import React, { useState } from 'react';
import { useQuery } from '@tanstack/react-query';
import { Eye, EyeOff, RefreshCw } from 'lucide-react';
import { getApiClient } from '../../api/client';
import type { HandoverConnection, HandoverInfo, Tenant } from '../../api/types';
import { CodeBlock, CopyField, LoadError, Loading, useFeedback } from '../ui';

const Connection: React.FC<{ title: string; name: string; note: string; connection: HandoverConnection; info: HandoverInfo }> = ({
  title,
  name,
  note,
  connection,
  info,
}) => (
  <section className="card space-y-4">
    <div>
      <h2 className="card-title">{title}</h2>
      <p className="text-sm text-gray-600 mt-1">{note}</p>
    </div>
    <div className="grid sm:grid-cols-2 gap-4">
      <CopyField label="Host" value={info.host} />
      <CopyField label="Port" value={String(connection.port)} />
    </div>
    <CopyField label="Password" value={info.password} />
    <CopyField label={`${name} connection string`} value={connection.connection_string} />
    <div>
      <h3 className="text-sm font-medium">WordPress</h3>
      <p className="text-sm text-gray-600 mt-1 mb-2">
        Paste into <code>wp-config.php</code> above the line "That's all, stop editing!".
      </p>
      <CodeBlock value={connection.wordpress_config} what={`${name} WordPress configuration`} copyLabel={`Copy ${name} WordPress Config`} />
    </div>
  </section>
);

const ConnectionTab: React.FC<{ tenant: Tenant }> = ({ tenant }) => {
  const name = tenant.tenant;
  const { notify } = useFeedback();
  const [shown, setShown] = useState(false);
  const [regenerating, setRegenerating] = useState(false);
  const { data: info, error, refetch } = useQuery<HandoverInfo, Error>({
    queryKey: ['handover', name],
    queryFn: () => getApiClient().getHandoverInfo(name),
    enabled: shown,
    gcTime: 0, // Do not keep passwords in memory
  });

  const regenerate = async () => {
    setRegenerating(true);
    try {
      await getApiClient().regenerateHandover(name);
      notify('Handover package regenerated');
      await refetch();
    } catch (err) {
      notify((err as Error).message, 'error');
    } finally {
      setRegenerating(false);
    }
  };

  if (!shown) {
    return (
      <div className="card text-center py-10">
        <p className="font-medium">Credentials are hidden</p>
        <p className="text-sm text-gray-600 mt-1 mb-4">They include the password for this tenant.</p>
        <button className="btn-primary" onClick={() => setShown(true)}>
          <Eye aria-hidden className="w-4 h-4" />
          Show Credentials
        </button>
      </div>
    );
  }

  return (
    <div className="space-y-6">
      <button className="btn" onClick={() => setShown(false)}>
        <EyeOff aria-hidden className="w-4 h-4" />
        Hide Credentials
      </button>

      {error ? (
        <LoadError what="the credentials" error={error} onRetry={refetch} />
      ) : !info ? (
        <Loading label="Loading credentials..." />
      ) : (
        <>
          {info.tls_connection && (
            <Connection title="TLS connection" name="TLS" note="Encrypted. Clients need the CA certificate below." connection={info.tls_connection} info={info} />
          )}
          {info.tls_connection && info.ca_certificate && (
            <section className="card">
              <h2 className="card-title">CA certificate</h2>
              <p className="text-sm text-gray-600 mt-1 mb-2">
                For WordPress, save it as <code>redis/redis-ca.pem</code> in the WordPress folder.
              </p>
              <CodeBlock value={info.ca_certificate} what="CA certificate" copyLabel="Copy CA Certificate" />
            </section>
          )}
          {info.plaintext_connection && (
            <Connection title="Plain text connection" name="Plain-Text" note="Not encrypted. Use it on private networks only." connection={info.plaintext_connection} info={info} />
          )}
          <section className="card">
            <h2 className="card-title">Handover text</h2>
            <p className="text-sm text-gray-600 mt-1 mb-2">
              Host, port and password, ready to send.
              {info.tls_connection && ' Send the CA certificate above with it.'}
            </p>
            <CodeBlock value={info.credentials_text} what="Credentials" copyLabel="Copy Credentials" />
            <div className="border-t mt-5 pt-5">
              <p className="text-sm text-gray-600 mb-2">
                The server also keeps a handover ZIP file. Build it again if it is missing or out of date.
              </p>
              <button className="btn" onClick={regenerate} disabled={regenerating}>
                <RefreshCw aria-hidden className="w-4 h-4" />
                {regenerating ? 'Regenerating...' : 'Regenerate Handover Package'}
              </button>
            </div>
          </section>
        </>
      )}
    </div>
  );
};

export default ConnectionTab;
