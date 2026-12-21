export class AppError extends Error {
  constructor(
    public readonly status: number,
    public readonly code: string,
    message: string,
    public readonly retryable = false,
    /** Extra top-level fields for the error body (for example `currentVersion` on a conflict). */
    public readonly details?: Record<string, unknown>,
  ) {
    super(message);
  }
}

export function errorBody(code: string, message: string, retryable: boolean, details?: Record<string, unknown>) {
  return { ...details, error: { code, message, retryable } };
}

export const notImplemented = () =>
  new AppError(501, 'not_implemented', 'This endpoint is not implemented yet.', false);
