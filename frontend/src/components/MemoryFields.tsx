/**
 * CachePilot - Memory limit inputs, shared by the create form and the tenant settings
 */

import React, { useState } from 'react';

export interface Memory {
  max: string;
  docker: string;
}

export interface MemoryErrors {
  max?: string;
  docker?: string;
}

// Same limits as api/models.py
export const checkMemory = ({ max, docker }: Memory): MemoryErrors => {
  const errors: MemoryErrors = {};
  const maxMb = Number(max);
  const dockerMb = Number(docker);
  if (!Number.isInteger(maxMb) || maxMb < 64 || maxMb > 4096) errors.max = 'Enter a whole number from 64 to 4096';
  if (!Number.isInteger(dockerMb) || dockerMb < 128 || dockerMb > 8192) errors.docker = 'Enter a whole number from 128 to 8192';
  else if (dockerMb < maxMb * 1.5) errors.docker = `Must be at least 1.5x max memory (${Math.ceil(maxMb * 1.5)} MB)`;
  return errors;
};

const MemoryFields: React.FC<{ memory: Memory; errors: MemoryErrors; onChange: (memory: Memory) => void }> = ({
  memory,
  errors,
  onChange,
}) => {
  // The container limit follows at twice the size until someone sets it by hand.
  const [follows, setFollows] = useState(Number(memory.docker) === Number(memory.max) * 2);
  const changeMax = (max: string) =>
    onChange({ max, docker: follows && Number(max) >= 64 ? String(Number(max) * 2) : memory.docker });

  return (
    <div className="grid sm:grid-cols-2 gap-6">
      <div>
        <label htmlFor="maxmemory_mb" className="label">Max memory (MB)</label>
        <input
          id="maxmemory_mb"
          type="number"
          className="input"
          value={memory.max}
          onChange={(e) => changeMax(e.target.value)}
          aria-invalid={!!errors.max}
          aria-describedby="maxmemory_mb-hint"
        />
        {errors.max ? (
          <p id="maxmemory_mb-hint" role="alert" className="field-error">{errors.max}</p>
        ) : (
          <p id="maxmemory_mb-hint" className="hint">Space for data, 64 to 4096. When it is full, Redis drops the least used keys.</p>
        )}
      </div>
      <div>
        <label htmlFor="docker_limit_mb" className="label">Container limit (MB)</label>
        <input
          id="docker_limit_mb"
          type="number"
          className="input"
          value={memory.docker}
          onChange={(e) => {
            setFollows(false);
            onChange({ ...memory, docker: e.target.value });
          }}
          aria-invalid={!!errors.docker}
          aria-describedby="docker_limit_mb-hint"
        />
        {errors.docker ? (
          <p id="docker_limit_mb-hint" role="alert" className="field-error">{errors.docker}</p>
        ) : (
          <p id="docker_limit_mb-hint" className="hint">Hard limit for the whole container. At least 1.5x max memory.</p>
        )}
      </div>
    </div>
  );
};

export default MemoryFields;
