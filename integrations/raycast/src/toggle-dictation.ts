import { closeMainWindow } from "@raycast/api";
import { showSyrupErrorHUD, toggleDictation } from "./lib/syrup";

export default async function Command(): Promise<void> {
  await closeMainWindow({ clearRootSearch: true });
  try {
    await toggleDictation();
  } catch (error) {
    await showSyrupErrorHUD(error, "Could Not Toggle Dictation");
  }
}
