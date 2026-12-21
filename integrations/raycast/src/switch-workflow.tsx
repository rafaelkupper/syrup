import {
  Action,
  ActionPanel,
  closeMainWindow,
  Color,
  Icon,
  List,
  openExtensionPreferences,
  showHUD,
} from "@raycast/api";
import { useCallback, useEffect, useState } from "react";
import {
  describeSyrupError,
  listWorkflows,
  openSettings,
  showSyrupErrorHUD,
  showSyrupErrorToast,
  startDictation,
  switchWorkflow,
  SyrupWorkflow,
  toggleDictation,
} from "./lib/syrup";

function accessoriesForWorkflow(workflow: SyrupWorkflow): List.Item.Accessory[] {
  const accessories: List.Item.Accessory[] = [];
  if (workflow.transcribeOnly) {
    accessories.push({ tag: "Transcribe" });
  }
  if (workflow.readsSelection) {
    accessories.push({ tag: { value: "Reads Selection", color: Color.Orange } });
  }
  if (workflow.active) {
    accessories.push({ tag: { value: "Active", color: Color.Green } });
  }
  return accessories;
}

export default function Command() {
  const [workflows, setWorkflows] = useState<SyrupWorkflow[]>([]);
  const [isLoading, setIsLoading] = useState(true);
  const [errorState, setErrorState] = useState<{ title: string; message: string } | null>(null);

  const loadWorkflows = useCallback(async () => {
    setIsLoading(true);
    setErrorState(null);
    try {
      const items = await listWorkflows();
      setWorkflows(items);
    } catch (error) {
      setWorkflows([]);
      setErrorState(describeSyrupError(error, "Could Not Load Workflows"));
    } finally {
      setIsLoading(false);
    }
  }, []);

  useEffect(() => {
    void loadWorkflows();
  }, [loadWorkflows]);

  async function handleSwitch(workflow: SyrupWorkflow): Promise<void> {
    try {
      const selected = await switchWorkflow(workflow.id);
      await showHUD(`Active workflow: ${selected.name}`);
    } catch (error) {
      await showSyrupErrorToast(error, "Could Not Switch Workflow");
    }
  }

  async function handleStartDictation(workflow: SyrupWorkflow): Promise<void> {
    await closeMainWindow({ clearRootSearch: true });
    try {
      await startDictation(workflow.id);
    } catch (error) {
      await showSyrupErrorHUD(error, "Could Not Start Dictation");
    }
  }

  async function handleToggleDictation(workflow: SyrupWorkflow): Promise<void> {
    await closeMainWindow({ clearRootSearch: true });
    try {
      await toggleDictation(workflow.id);
    } catch (error) {
      await showSyrupErrorHUD(error, "Could Not Toggle Dictation");
    }
  }

  async function handleOpenSettings(): Promise<void> {
    try {
      await openSettings();
      await closeMainWindow({ clearRootSearch: true });
    } catch (error) {
      await showSyrupErrorToast(error, "Could Not Open Syrup Settings");
    }
  }

  return (
    <List isLoading={isLoading} searchBarPlaceholder="Search Syrup workflows...">
      {errorState ? (
        <List.EmptyView
          icon={Icon.ExclamationMark}
          title={errorState.title}
          description={errorState.message}
          actions={
            <ActionPanel>
              <Action title="Retry" icon={Icon.ArrowClockwise} onAction={loadWorkflows} />
              <Action
                title="Open Extension Preferences"
                icon={Icon.Gear}
                onAction={openExtensionPreferences}
              />
            </ActionPanel>
          }
        />
      ) : (
        workflows.map((workflow) => {
          const canDictate = workflow.input === "voice" && !workflow.readsSelection;
          const subtitle = workflow.input === "voice" ? "Voice" : "Selected text";

          return (
            <List.Item
              key={workflow.id}
              title={workflow.name}
              subtitle={subtitle}
              icon={
                workflow.active
                  ? { source: Icon.CheckCircle, tintColor: Color.Green }
                  : workflow.input === "voice"
                    ? Icon.Microphone
                    : Icon.Document
              }
              accessories={accessoriesForWorkflow(workflow)}
              keywords={[
                workflow.input,
                workflow.active ? "active" : "",
                workflow.transcribeOnly ? "transcribe" : "transform",
              ].filter(Boolean)}
              actions={
                <ActionPanel>
                  <Action
                    title="Switch to Workflow"
                    icon={Icon.CheckCircle}
                    onAction={() => handleSwitch(workflow)}
                  />
                  {canDictate && (
                    <>
                      <Action
                        title="Start Dictation with Workflow"
                        icon={Icon.Microphone}
                        shortcut={{ modifiers: ["cmd", "shift"], key: "return" }}
                        onAction={() => handleStartDictation(workflow)}
                      />
                      <Action
                        title="Toggle Dictation with Workflow"
                        icon={Icon.Play}
                        shortcut={{ modifiers: ["cmd"], key: "t" }}
                        onAction={() => handleToggleDictation(workflow)}
                      />
                    </>
                  )}
                  <ActionPanel.Section>
                    <Action
                      title="Refresh Workflows"
                      icon={Icon.ArrowClockwise}
                      shortcut={{ modifiers: ["cmd"], key: "r" }}
                      onAction={loadWorkflows}
                    />
                    <Action
                      title="Open Syrup Settings"
                      icon={Icon.Gear}
                      shortcut={{ modifiers: ["cmd"], key: "," }}
                      onAction={handleOpenSettings}
                    />
                  </ActionPanel.Section>
                </ActionPanel>
              }
            />
          );
        })
      )}
    </List>
  );
}
