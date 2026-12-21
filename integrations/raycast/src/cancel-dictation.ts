import { showHUD } from "@raycast/api";
import { cancelDictation, showSyrupErrorHUD } from "./lib/syrup";

export default async function Command(): Promise<void> {
  try {
    await cancelDictation();
    await showHUD("Canceled Syrup dictation");
  } catch (error) {
    await showSyrupErrorHUD(error, "Could Not Cancel Dictation");
  }
}
