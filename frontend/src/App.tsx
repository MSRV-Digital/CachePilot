/**
 * CachePilot - Main Application Component
 * 
 * Root component with routing, authentication, and layout management.
 * 
 * @author Patrick Schlesinger <cachepilot@msrv-digital.de>
 * @company MSRV Digital
 * @version 2.1.2-Beta
 * @license MIT
 * 
 * Copyright (c) 2025 Patrick Schlesinger, MSRV Digital
 */

import React, { useState, useEffect } from 'react';
import { useQueryClient } from '@tanstack/react-query';
import { BrowserRouter, Routes, Route, Navigate } from 'react-router-dom';
import { getApiClient, AUTH_ERROR_EVENT, ApiClient } from './api/client';
import { useAuth } from './hooks/useAuth';
import Layout from './components/Layout';
import Dashboard from './components/Dashboard';
import TenantList from './components/TenantList';
import TenantDetail from './components/TenantDetail';
import CreateTenant from './components/CreateTenant';
import Health from './components/Health';

// Login component
const Login: React.FC<{ onLogin: (key: string) => void; authError?: string }> = ({ onLogin, authError }) => {
  const [apiKey, setApiKey] = useState('');
  const [error, setError] = useState('');
  const [isValidating, setIsValidating] = useState(false);

  const handleSubmit = async (e: React.FormEvent) => {
    e.preventDefault();
    setError('');
    
    if (!apiKey.trim()) {
      setError('Please enter an API key');
      return;
    }

    setIsValidating(true);
    
    try {
      // Create temporary client to validate key
      const tempClient = new ApiClient(apiKey.trim());
      const isValid = await tempClient.validateApiKey();
      
      if (isValid) {
        onLogin(apiKey.trim());
      } else {
        setError('Invalid API key. Please check and try again.');
      }
    } catch (err) {
      const errorMessage = err instanceof Error ? err.message : 'Failed to validate API key';
      setError(errorMessage);
    } finally {
      setIsValidating(false);
    }
  };

  return (
    <main className="min-h-screen flex items-center justify-center p-4">
      <div className="card max-w-md w-full sm:p-8">
        <h1 className="text-2xl font-semibold">CachePilot</h1>
        <p className="text-sm text-gray-600 mt-1 mb-6">Sign in with your API key.</p>

        {authError && !error && (
          <p role="alert" className="mb-4 rounded-md bg-red-50 p-3 text-sm text-status-stopped">{authError}</p>
        )}

        <form onSubmit={handleSubmit}>
          <label htmlFor="apiKey" className="label">API key</label>
          <input
            id="apiKey"
            type="password"
            className="input"
            value={apiKey}
            onChange={(e) => setApiKey(e.target.value)}
            aria-invalid={!!error}
            aria-describedby={error ? 'apiKey-error' : undefined}
            autoComplete="current-password"
            autoFocus
          />
          {error && <p id="apiKey-error" role="alert" className="field-error">{error}</p>}
          <button type="submit" className="btn-primary w-full mt-4" disabled={isValidating}>
            {isValidating ? 'Checking key...' : 'Sign in'}
          </button>
        </form>

        <p className="text-xs text-gray-600 mt-6">No key yet? Create one on the server:</p>
        <code className="block mt-2 rounded-md bg-gray-100 p-2 text-xs">cachepilot api key generate frontend</code>
      </div>
    </main>
  );
};

const AUTH_ERROR_STORAGE_KEY = 'cachepilot-auth-error';

const App: React.FC = () => {
  const { apiKey, setApiKey, isAuthenticated, logout } = useAuth();
  const queryClient = useQueryClient();
  const [authError, setAuthError] = useState(false);
  const [authErrorMessage, setAuthErrorMessage] = useState(() => {
    // Check for stored auth error on mount
    return sessionStorage.getItem(AUTH_ERROR_STORAGE_KEY) || '';
  });
  const [isInitialized, setIsInitialized] = useState(false);

  // Listen for auth errors globally
  useEffect(() => {
    const handleAuthError = (event: Event) => {
      const customEvent = event as CustomEvent<{ message: string }>;
      const message = customEvent.detail.message || 'Authentication failed. Please log in again.';
      console.warn('Authentication error:', message);
      
      // Logout clears sessionStorage, so store the message after it.
      logout();
      sessionStorage.setItem(AUTH_ERROR_STORAGE_KEY, message);
      setAuthErrorMessage(message);
      setAuthError(true);
    };

    window.addEventListener(AUTH_ERROR_EVENT, handleAuthError);
    
    return () => {
      window.removeEventListener(AUTH_ERROR_EVENT, handleAuthError);
    };
  }, [logout]);

  useEffect(() => {
    if (apiKey) {
      // Initialize API client with the key
      try {
        getApiClient(apiKey);
        setAuthError(false);
        setAuthErrorMessage('');
        setIsInitialized(true);
      } catch (error) {
        console.error('Failed to initialize API client:', error);
        setAuthError(true);
        setAuthErrorMessage('Failed to initialize API client');
        setIsInitialized(false);
        logout();
      }
    } else {
      // The next key must not see data loaded with this one.
      queryClient.clear();
      setIsInitialized(false);
    }
  }, [apiKey, logout, queryClient]);

  const handleLogin = (key: string) => {
    // Clear any stored auth errors on successful login
    sessionStorage.removeItem(AUTH_ERROR_STORAGE_KEY);
    setApiKey(key);
    setAuthError(false);
    setAuthErrorMessage('');
  };

  // Show login if not authenticated or auth error
  if (!isAuthenticated || authError) {
    return <Login onLogin={handleLogin} authError={authErrorMessage} />;
  }

  // Show loading while initializing API client
  if (!isInitialized) {
    return <div className="min-h-screen flex items-center justify-center">
      <div className="text-gray-500">Initializing...</div>
    </div>;
  }

  return (
    <BrowserRouter>
      <Layout onLogout={logout}>
        <Routes>
          <Route path="/" element={<Dashboard />} />
          <Route path="/tenants" element={<TenantList />} />
          <Route path="/tenants/new" element={<CreateTenant />} />
          <Route path="/tenants/:name" element={<TenantDetail />} />
          <Route path="/health" element={<Health />} />
          <Route path="*" element={<Navigate to="/" replace />} />
        </Routes>
      </Layout>
    </BrowserRouter>
  );
};

export default App;
