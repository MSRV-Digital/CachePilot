/**
 * CachePilot - Shared interface parts
 *
 * Messages, confirmation dialog, page header and the small display pieces
 * used by every page.
 */

import React, { createContext, useCallback, useContext, useEffect, useRef, useState } from 'react';
import { AlertTriangle, CheckCircle, Copy, X } from 'lucide-react';
import { getStatusTint } from '../utils/format';

interface ConfirmOptions {
  title: string;
  body: React.ReactNode;
  action: string;
  danger?: boolean;
  typeToConfirm?: string;
}

interface Feedback {
  notify: (text: string, type?: 'success' | 'error') => void;
  confirm: (options: ConfirmOptions) => Promise<boolean>;
}

const FeedbackContext = createContext<Feedback | null>(null);

export const useFeedback = (): Feedback => {
  const feedback = useContext(FeedbackContext);
  if (!feedback) throw new Error('useFeedback needs a FeedbackProvider');
  return feedback;
};

const ConfirmDialog: React.FC<{ options: ConfirmOptions; onClose: (ok: boolean) => void }> = ({ options, onClose }) => {
  const ref = useRef<HTMLDialogElement>(null);
  const [typed, setTyped] = useState('');

  useEffect(() => {
    if (!ref.current?.open) ref.current?.showModal();
  }, []);

  // close() gives the focus back to the button that opened the dialog.
  const finish = (ok: boolean) => {
    ref.current?.close();
    onClose(ok);
  };

  return (
    <dialog
      ref={ref}
      aria-labelledby="confirm-title"
      onCancel={(e) => {
        e.preventDefault();
        finish(false);
      }}
      className="w-[calc(100%-2rem)] max-w-md rounded-lg p-6"
    >
      <form
        onSubmit={(e) => {
          e.preventDefault();
          finish(true);
        }}
      >
        <h2 id="confirm-title" className="text-lg font-semibold">{options.title}</h2>
        <div className="mt-2 text-sm text-gray-700 space-y-2">{options.body}</div>
        {options.typeToConfirm && (
          <div className="mt-4">
            <label htmlFor="confirm-text" className="label">
              Type <span className="font-mono">{options.typeToConfirm}</span> to confirm
            </label>
            <input
              id="confirm-text"
              className="input font-mono"
              autoComplete="off"
              value={typed}
              onChange={(e) => setTyped(e.target.value)}
            />
          </div>
        )}
        <div className="mt-6 flex justify-end gap-2">
          <button type="button" className="btn" onClick={() => finish(false)}>Cancel</button>
          <button
            type="submit"
            className={options.danger ? 'btn-danger' : 'btn-primary'}
            disabled={!!options.typeToConfirm && typed !== options.typeToConfirm}
          >
            {options.action}
          </button>
        </div>
      </form>
    </dialog>
  );
};

interface Message {
  id: number;
  text: string;
  type: 'success' | 'error';
}

export const FeedbackProvider: React.FC<{ children: React.ReactNode }> = ({ children }) => {
  const [messages, setMessages] = useState<Message[]>([]);
  const [pending, setPending] = useState<{ options: ConfirmOptions; resolve: (ok: boolean) => void } | null>(null);
  const nextId = useRef(0);

  const dismiss = useCallback((id: number) => setMessages((all) => all.filter((m) => m.id !== id)), []);

  const notify = useCallback((text: string, type: 'success' | 'error' = 'success') => {
    const id = nextId.current++;
    setMessages((all) => [...all.slice(-2), { id, text, type }]);
    // Errors stay until dismissed, so nobody misses one.
    if (type === 'success') setTimeout(() => dismiss(id), 5000);
  }, [dismiss]);

  const confirm = useCallback(
    (options: ConfirmOptions) => new Promise<boolean>((resolve) => setPending({ options, resolve })),
    [],
  );
  const [feedback] = useState({ notify, confirm });

  return (
    <FeedbackContext.Provider value={feedback}>
      {children}
      {pending && (
        <ConfirmDialog
          options={pending.options}
          onClose={(ok) => {
            setPending(null);
            pending.resolve(ok);
          }}
        />
      )}
      <div aria-live="polite" className="fixed bottom-4 right-4 left-4 sm:left-auto sm:w-96 space-y-2 z-50">
        {messages.map((message) => (
          <div
            key={message.id}
            role={message.type === 'error' ? 'alert' : undefined}
            className="flex items-start gap-3 rounded-lg border border-gray-300 bg-white p-4 text-sm shadow-lg"
          >
            {message.type === 'success' ? (
              <CheckCircle aria-hidden className="w-5 h-5 shrink-0 text-status-running" />
            ) : (
              <AlertTriangle aria-hidden className="w-5 h-5 shrink-0 text-status-stopped" />
            )}
            <p className="flex-1 min-w-0 break-words whitespace-pre-line max-h-48 overflow-y-auto">{message.text}</p>
            <button onClick={() => dismiss(message.id)} aria-label="Dismiss message" className="text-gray-600 hover:text-gray-900">
              <X className="w-4 h-4" />
            </button>
          </div>
        ))}
      </div>
    </FeedbackContext.Provider>
  );
};

export const useCopy = () => {
  const { notify } = useFeedback();
  return async (text: string, label: string) => {
    try {
      await navigator.clipboard.writeText(text);
      notify(`${label} copied to clipboard`);
    } catch {
      notify('The browser blocked the clipboard. Select the text and copy it by hand.', 'error');
    }
  };
};

export const PageHeader: React.FC<{ title: string; subtitle?: React.ReactNode; children?: React.ReactNode }> = ({
  title,
  subtitle,
  children,
}) => {
  useEffect(() => {
    document.title = `${title} - CachePilot`;
  }, [title]);

  return (
    <div className="flex flex-wrap items-start justify-between gap-4">
      <div className="min-w-0">
        <h1 className="text-2xl font-semibold break-words">{title}</h1>
        {subtitle && <div className="text-sm text-gray-600 mt-1">{subtitle}</div>}
      </div>
      {children && <div className="flex flex-wrap gap-2">{children}</div>}
    </div>
  );
};

export const StatusBadge: React.FC<{ status: string }> = ({ status }) => (
  <span className={`status-badge ${getStatusTint(status)}`}>
    <span aria-hidden className="w-1.5 h-1.5 rounded-full bg-current" />
    {status}
  </span>
);

export const Loading: React.FC<{ label: string }> = ({ label }) => (
  <p role="status" className="py-12 text-center text-sm text-gray-600">{label}</p>
);

export const LoadError: React.FC<{ what: string; error: Error; onRetry: () => void }> = ({ what, error, onRetry }) => (
  <div role="alert" className="card flex flex-wrap items-center justify-between gap-4">
    <div className="flex items-start gap-3 min-w-0">
      <AlertTriangle aria-hidden className="w-5 h-5 shrink-0 text-status-stopped" />
      <div className="min-w-0">
        <p className="font-medium">Could not load {what}</p>
        <p className="text-sm text-gray-600 break-words">{error.message}</p>
      </div>
    </div>
    <button className="btn" onClick={onRetry}>Try again</button>
  </div>
);

// For a page that still shows earlier data after a refresh failed
export const Stale: React.FC<{ error: Error | null }> = ({ error }) =>
  error && (
    <p role="alert" className="rounded-md bg-yellow-50 p-3 text-sm text-status-warning">
      Could not refresh, so these figures may be out of date. {error.message}
    </p>
  );

// Label and value pairs
export const Facts: React.FC<{ items: [string, React.ReactNode][] }> = ({ items }) => (
  <dl className="text-sm divide-y divide-gray-200">
    {items.map(([label, value]) => (
      <div key={label} className="flex justify-between gap-4 py-2.5">
        <dt className="text-gray-600">{label}</dt>
        <dd className="text-right font-medium tabular-nums">{value}</dd>
      </div>
    ))}
  </dl>
);

export const CopyField: React.FC<{ label: string; value: string }> = ({ label, value }) => {
  const copy = useCopy();
  return (
    <div>
      <p className="text-xs text-gray-600 mb-1">{label}</p>
      <div className="flex items-center gap-2">
        <code className="flex-1 min-w-0 rounded-md bg-gray-100 px-3 py-2 text-xs overflow-x-auto whitespace-nowrap">{value}</code>
        <button className="btn-icon" aria-label={`Copy ${label}`} title={`Copy ${label}`} onClick={() => copy(value, label)}>
          <Copy className="w-4 h-4" />
        </button>
      </div>
    </div>
  );
};

export const CodeBlock: React.FC<{ value: string; copyLabel: string; what: string }> = ({ value, copyLabel, what }) => {
  const copy = useCopy();
  return (
    <div>
      <pre className="rounded-md bg-gray-100 p-3 text-xs overflow-auto max-h-72">{value}</pre>
      <button className="btn mt-2" onClick={() => copy(value, what)}>
        <Copy aria-hidden className="w-4 h-4" />
        {copyLabel}
      </button>
    </div>
  );
};
