/** Error with a stable, language-independent code for control-flow checks.
 *  Localised messages change with the system language and must never be
 *  compared as sentinels; callers branch on the code instead. */
export interface CodedError {
  code?: string;
}

export const ERROR_CODE_NO_ACCOUNT: string = 'no_account';

export function errorWithCode(code: string, message: string): Error {
  const error: Error = new Error(message);
  (error as object as CodedError).code = code;
  return error;
}

export function hasErrorCode(error: Object, code: string): boolean {
  return (error as object as CodedError).code === code;
}
