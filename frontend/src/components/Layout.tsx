/**
 * CachePilot - Layout Component
 * 
 * Main layout wrapper with navigation and sidebar.
 * 
 * @author Patrick Schlesinger <cachepilot@msrv-digital.de>
 * @company MSRV Digital
 * @version 2.1.2-Beta
 * @license MIT
 * 
 * Copyright (c) 2025 Patrick Schlesinger, MSRV Digital
 */

import React from 'react';
import { Link, NavLink } from 'react-router-dom';
import { Terminal, LogOut } from 'lucide-react';

interface LayoutProps {
  children: React.ReactNode;
  onLogout: () => void;
}

const PAGES = [
  { to: '/', label: 'Dashboard' },
  { to: '/tenants', label: 'Tenants' },
  { to: '/health', label: 'Health' },
];

const Layout: React.FC<LayoutProps> = ({ children, onLogout }) => (
  <div className="min-h-screen flex flex-col">
    <a href="#content" className="sr-only focus:not-sr-only focus:absolute focus:m-2 focus:z-50 btn">
      Skip to content
    </a>
    <header className="border-b bg-white sticky top-0 z-10">
      <div className="max-w-6xl mx-auto px-4 flex flex-wrap items-center gap-x-8 justify-between sm:justify-start">
        <Link to="/" className="flex items-center gap-2 py-3 font-semibold">
          <Terminal aria-hidden className="w-5 h-5" />
          CachePilot
        </Link>
        <nav aria-label="Main" className="order-last sm:order-none w-full sm:w-auto flex gap-6 text-sm">
          {PAGES.map((page) => (
            <NavLink
              key={page.to}
              to={page.to}
              end={page.to === '/'}
              className={({ isActive }) =>
                `py-3 border-b-2 ${isActive ? 'border-gray-900 font-medium' : 'border-transparent text-gray-600 hover:text-gray-900'}`
              }
            >
              {page.label}
            </NavLink>
          ))}
        </nav>
        <button onClick={onLogout} className="sm:ml-auto flex items-center gap-2 py-3 text-sm text-gray-600 hover:text-gray-900">
          <LogOut aria-hidden className="w-4 h-4" />
          Logout
        </button>
      </div>
    </header>

    <main id="content" className="flex-1 w-full max-w-6xl mx-auto px-4 py-8">{children}</main>

    <footer className="max-w-6xl w-full mx-auto px-4 py-6 text-xs text-gray-600">
      CachePilot v2.1.2-Beta by MSRV Digital.{' '}
      <a href="https://github.com/MSRV-Digital/CachePilot" target="_blank" rel="noopener noreferrer" className="underline">
        GitHub
      </a>
    </footer>
  </div>
);

export default Layout;
