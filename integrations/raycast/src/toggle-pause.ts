import { showHUD } from "@raycast/api";
import { getStatus, pauseShortcuts, resumeShortcuts, showSyrupErrorHUD } from "./lib/syrup";

export default async function Command(): Promise<void> {
  try {
    const status = await getStatus();
    if (status.paused) {
      await resumeShortcuts();
      const updated = await getStatus();
      if (updated.paused && updated.pauseReasons.includes("focus")) {
        await showHUD("Syrup shortcuts remain paused by your active Focus filter");
      } else {
        await showHUD("Resumed Syrup shortcuts");
      }
    } else {
      await pauseShortcuts();
      await showHUD("Paused Syrup shortcuts");
    }
  } catch (error) {
    await showSyrupErrorHUD(error, "Could Not Toggle Pause");
  }
}
