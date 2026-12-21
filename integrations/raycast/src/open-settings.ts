import { closeMainWindow } from "@raycast/api";
import { openSettings, showSyrupErrorHUD } from "./lib/syrup";

export default async function Command(): Promise<void> {
  try {
    await openSettings();
    await closeMainWindow({ clearRootSearch: true });
  } catch (error) {
    await showSyrupErrorHUD(error, "Could Not Open Syrup Settings");
  }
}
