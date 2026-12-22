import { api } from "./api";

export const NOT_CONFIRMED =
  "The server did not confirm the deletion, so your account may still be here. Check your connection and try again.";

/** Deletes the signed-in user and everything they own (AUTH-003). Resolves to "" once they are
 * gone, or to what to tell the person. */
export async function deleteUser(): Promise<string> {
  try {
    const { response } = await api.DELETE("/v1/user");
    // 401: this token went with the user, so an earlier try got through and its answer was lost.
    return response.ok || response.status === 401 ? "" : NOT_CONFIRMED;
  } catch {
    return NOT_CONFIRMED;
  }
}
