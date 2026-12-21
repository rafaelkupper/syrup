import { showHUD } from "@raycast/api";
import { showSyrupErrorHUD, stopDictation } from "./lib/syrup";

export default async function Command(): Promise<void> {
  try {
    await stopDictation();
    await showHUD("Stopped Syrup dictation");
  } catch (error) {
    await showSyrupErrorHUD(error, "Could Not Stop Dictation");
  }
}
