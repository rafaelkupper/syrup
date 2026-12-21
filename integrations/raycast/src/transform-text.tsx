import {
  Action,
  ActionPanel,
  Clipboard,
  Detail,
  Form,
  getSelectedText,
  Icon,
  List,
  openExtensionPreferences,
  showHUD,
  showToast,
  Toast,
  useNavigation,
} from "@raycast/api";
import { useCallback, useEffect, useState } from "react";
import {
  describeSyrupError,
  listWorkflows,
  MAXIMUM_TRANSFORM_CHARACTERS,
  openSettings,
  showSyrupErrorToast,
  SyrupWorkflow,
  transformText,
} from "./lib/syrup";

interface TransformFormValues {
  workflowID: string;
  text: string;
}

interface TransformResultViewProps {
  workflowName: string;
  result: string;
}

function TransformResultView({ workflowName, result }: TransformResultViewProps) {
  const { pop } = useNavigation();

  return (
    <Detail
      markdown={result}
      navigationTitle={workflowName}
      metadata={
        <Detail.Metadata>
          <Detail.Metadata.Label title="Workflow" text={workflowName} />
          <Detail.Metadata.Label title="Characters" text={result.length.toLocaleString("en-US")} />
        </Detail.Metadata>
      }
      actions={
        <ActionPanel>
          <Action.CopyToClipboard title="Copy to Clipboard" content={result} />
          <Action.Paste title="Paste into Active App" content={result} />
          <Action title="Transform More Text" icon={Icon.ArrowLeft} onAction={pop} />
        </ActionPanel>
      }
    />
  );
}

export default function Command() {
  const { push } = useNavigation();
  const [workflows, setWorkflows] = useState<SyrupWorkflow[]>([]);
  const [selectedWorkflowID, setSelectedWorkflowID] = useState<string>("");
  const [text, setText] = useState<string>("");
  const [isLoading, setIsLoading] = useState(true);
  const [isTransforming, setIsTransforming] = useState(false);
  const [errorState, setErrorState] = useState<{ title: string; message: string } | null>(null);

  const loadInitialState = useCallback(async (prefillSelection: boolean) => {
    setIsLoading(true);
    setErrorState(null);
    try {
      const [allWorkflows, selection] = await Promise.all([
        listWorkflows(),
        prefillSelection
          ? getSelectedText().catch(() => "")
          : Promise.resolve<string | null>(null),
      ]);

      const transformable = allWorkflows.filter((workflow) => !workflow.transcribeOnly);
      setWorkflows(transformable);

      const defaultWorkflow = transformable.find((workflow) => workflow.active) ?? transformable[0];
      setSelectedWorkflowID(defaultWorkflow ? defaultWorkflow.id : "");

      if (typeof selection === "string" && selection.length > 0) {
        setText(selection);
      }
    } catch (error) {
      setWorkflows([]);
      setErrorState(describeSyrupError(error, "Could Not Load Workflows"));
    } finally {
      setIsLoading(false);
    }
  }, []);

  useEffect(() => {
    void loadInitialState(true);
  }, [loadInitialState]);

  async function runTransform(
    values: TransformFormValues,
    delivery: "view" | "copy" | "paste",
  ): Promise<void> {
    if (isTransforming) {
      return;
    }

    const workflowID = values.workflowID || selectedWorkflowID;
    const inputText = values.text;
    const trimmed = inputText.trim();

    if (!trimmed) {
      await showToast({
        style: Toast.Style.Failure,
        title: "Enter Text to Transform",
        message: "Provide text in the field or select text before opening this command.",
      });
      return;
    }

    if (trimmed.length > MAXIMUM_TRANSFORM_CHARACTERS) {
      await showToast({
        style: Toast.Style.Failure,
        title: "Text Too Long",
        message: `Syrup accepts up to ${MAXIMUM_TRANSFORM_CHARACTERS.toLocaleString("en-US")} characters.`,
      });
      return;
    }

    setIsTransforming(true);
    const toast = await showToast({
      style: Toast.Style.Animated,
      title: "Transforming text with Syrup...",
    });

    try {
      const output = await transformText(inputText, workflowID || undefined);
      const workflowName =
        workflows.find((workflow) => workflow.id === workflowID)?.name ?? "Syrup";

      if (delivery === "copy") {
        await Clipboard.copy(output);
        await toast.hide();
        await showHUD("Copied transformed text");
      } else if (delivery === "paste") {
        await toast.hide();
        await Clipboard.paste(output);
      } else {
        await toast.hide();
        push(<TransformResultView workflowName={workflowName} result={output} />);
      }
    } catch (error) {
      await toast.hide();
      await showSyrupErrorToast(error, "Transformation Failed");
    } finally {
      setIsTransforming(false);
    }
  }

  async function handleOpenSettings(): Promise<void> {
    try {
      await openSettings();
    } catch (error) {
      await showSyrupErrorToast(error, "Could Not Open Syrup Settings");
    }
  }

  function extractFormValues(values: Form.Values): TransformFormValues {
    return {
      workflowID: typeof values.workflowID === "string" ? values.workflowID : "",
      text: typeof values.text === "string" ? values.text : "",
    };
  }

  if (errorState) {
    return (
      <List isLoading={isLoading}>
        <List.EmptyView
          icon={Icon.ExclamationMark}
          title={errorState.title}
          description={errorState.message}
          actions={
            <ActionPanel>
              <Action
                title="Retry"
                icon={Icon.ArrowClockwise}
                onAction={() => loadInitialState(false)}
              />
              <Action
                title="Open Extension Preferences"
                icon={Icon.Gear}
                onAction={openExtensionPreferences}
              />
            </ActionPanel>
          }
        />
      </List>
    );
  }

  if (!isLoading && workflows.length === 0) {
    return (
      <List>
        <List.EmptyView
          icon={Icon.Document}
          title="No Transform Workflows Available"
          description="Transcribe-only workflows do not transform text. Add a Translate, Polish, or Custom workflow in Syrup Settings."
          actions={
            <ActionPanel>
              <Action title="Open Syrup Settings" icon={Icon.Gear} onAction={handleOpenSettings} />
              <Action
                title="Refresh Workflows"
                icon={Icon.ArrowClockwise}
                onAction={() => loadInitialState(false)}
              />
            </ActionPanel>
          }
        />
      </List>
    );
  }

  return (
    <Form
      isLoading={isLoading || isTransforming}
      actions={
        <ActionPanel>
          <Action.SubmitForm
            title="Transform & View Result"
            icon={Icon.Stars}
            onSubmit={(values) => runTransform(extractFormValues(values), "view")}
          />
          <Action.SubmitForm
            title="Transform & Copy to Clipboard"
            icon={Icon.Clipboard}
            shortcut={{ modifiers: ["cmd", "shift"], key: "c" }}
            onSubmit={(values) => runTransform(extractFormValues(values), "copy")}
          />
          <Action.SubmitForm
            title="Transform & Paste into Active App"
            icon={Icon.Document}
            shortcut={{ modifiers: ["cmd", "shift"], key: "v" }}
            onSubmit={(values) => runTransform(extractFormValues(values), "paste")}
          />
          <ActionPanel.Section>
            <Action
              title="Refresh Workflows"
              icon={Icon.ArrowClockwise}
              shortcut={{ modifiers: ["cmd"], key: "r" }}
              onAction={() => loadInitialState(false)}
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
    >
      <Form.Dropdown
        id="workflowID"
        title="Workflow"
        value={selectedWorkflowID}
        onChange={setSelectedWorkflowID}
      >
        {workflows.map((workflow) => (
          <Form.Dropdown.Item
            key={workflow.id}
            value={workflow.id}
            title={workflow.active ? `${workflow.name} (Active)` : workflow.name}
          />
        ))}
      </Form.Dropdown>
      <Form.TextArea
        id="text"
        title="Text"
        placeholder="Enter or paste text to transform..."
        value={text}
        onChange={setText}
        info="Sent to Syrup over standard input (up to 20,000 characters). Never logged or saved to Syrup history."
      />
    </Form>
  );
}
