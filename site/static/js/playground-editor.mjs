import { acceptCompletion, autocompletion, closeCompletion, insertCompletionText, pickedCompletion, selectedCompletion } from "@codemirror/autocomplete";
import { defaultKeymap, history, historyKeymap } from "@codemirror/commands";
import { Annotation, EditorState, Prec } from "@codemirror/state";
import { Decoration, EditorView, keymap, ViewPlugin, WidgetType } from "@codemirror/view";

const replacement = Annotation.define();

class InlineSuffix extends WidgetType {
  constructor(text) {
    super();
    this.text = text;
  }

  eq(other) { return this.text === other.text; }

  toDOM(view) {
    const span = view.dom.ownerDocument.createElement("span");
    span.className = "playground-inline-suggestion";
    span.setAttribute("aria-hidden", "true");
    span.textContent = this.text;
    return span;
  }
}

function inlineSuggestion(view) {
  const completion = selectedCompletion(view.state);
  if (completion?.document !== view.state.doc) return Decoration.none;
  const item = completion.suggestion;
  const selection = view.state.selection.main;
  if (!item || !selection.empty || selection.head !== item.end) return Decoration.none;

  const prefix = view.state.sliceDoc(item.start, item.end);
  if (!item.text.startsWith(prefix) || item.text.length === prefix.length) return Decoration.none;
  return Decoration.set(Decoration.widget({
    widget: new InlineSuffix(item.text.slice(prefix.length)),
    side: 1,
  }).range(selection.head));
}

const ghostText = ViewPlugin.fromClass(class {
  constructor(view) { this.decorations = inlineSuggestion(view); }
  update(update) { this.decorations = inlineSuggestion(update.view); }
}, { decorations: plugin => plugin.decorations });

export function createPlaygroundEditor({ parent, value, onChange, requestCompletions }) {
  const view = new EditorView({
    parent,
    state: EditorState.create({
      doc: value,
      extensions: [
        history(),
        keymap.of([...defaultKeymap, ...historyKeymap]),
        EditorState.tabSize.of(2),
        EditorView.contentAttributes.of({
          "aria-labelledby": "playground-input-label",
          "aria-describedby": "playground-input-help",
          spellcheck: "false",
          autocapitalize: "off",
        }),
        autocompletion({
          activateOnTypingDelay: 120,
          icons: false,
          override: [async context => {
            if (!context.state.selection.main.empty) return null;
            const suggestions = await requestCompletions(context);
            if (context.aborted || !suggestions.length) return null;
            return {
              from: context.pos,
              filter: false,
              options: suggestions.map(item => ({
                label: item.label,
                suggestion: item,
                document: context.state.doc,
                apply(editor, completion) {
                  if (editor.state.doc !== context.state.doc || editor.state.selection.main.head !== context.pos) return;
                  editor.dispatch({
                    ...insertCompletionText(editor.state, item.text, item.start, item.end),
                    annotations: pickedCompletion.of(completion),
                  });
                },
              })),
            };
          }],
        }),
        ghostText,
        Prec.high(keymap.of([{ key: "Tab", run: acceptCompletion }])),
        EditorView.updateListener.of(update => {
          if (update.docChanged && !update.transactions.some(tr => tr.annotation(replacement))) onChange();
        }),
      ],
    }),
  });
  return {
    get value() { return view.state.doc.toString(); },
    set value(text) {
      closeCompletion(view);
      view.dispatch({
        changes: { from: 0, to: view.state.doc.length, insert: text },
        selection: { anchor: 0 },
        annotations: replacement.of(true),
      });
    },
    closeCompletion() { closeCompletion(view); },
    focus() { view.focus(); },
  };
}
