import { closeMainWindow } from "@raycast/api";
import { showSyrupErrorHUD, startDictation } from "./lib/syrup";

export default async function Command(): Promise<void> {
  await closeMainWindow({ clearRootSearch: true });
  try {
    await startDictation();
  } catch (error) {
    await showSyrupErrorHUD(error, "Could Not Start Dictation");
  }
}
