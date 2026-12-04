import { acceptCompletion, autocompletion, closeCompletion, completionKeymap, insertCompletionText, pickedCompletion, selectedCompletion } from "@codemirror/autocomplete";
import { defaultKeymap, history, historyKeymap } from "@codemirror/commands";
import { Annotation, EditorState, Prec, StateEffect, StateField } from "@codemirror/state";
import { Decoration, EditorView, keymap, ViewPlugin, WidgetType } from "@codemirror/view";

const replacement = Annotation.define();
const showDiagnostics = StateEffect.define();
const diagnosticsField = StateField.define({
  create: () => Decoration.none,
  update(current, transaction) {
    for (const effect of transaction.effects) {
      if (effect.is(showDiagnostics)) return effect.value;
    }
    return transaction.docChanged ? Decoration.none : current;
  },
  provide: field => EditorView.decorations.from(field),
});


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

function isCurrent(state, completion) {
  const selection = state.selection.main;
  return completion?.document === state.doc && selection.empty && selection.head === completion.position;
}

function acceptCurrent(view, explicitOnly = false) {
  const completion = selectedCompletion(view.state);
  return isCurrent(view.state, completion) && (!explicitOnly || completion.explicit) && acceptCompletion(view);
}

export function createPlaygroundEditor({ parent, value, selection, onChange, requestCompletions }) {
  const view = new EditorView({
    parent,
    state: EditorState.create({
      doc: value,
      selection,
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
          defaultKeymap: false,
          override: [async context => {
            if (!context.state.selection.main.empty) return null;
            const suggestions = (await requestCompletions(context)).filter(item =>
              item.text.trimEnd() !== context.state.sliceDoc(item.start, item.end),
            );
            if (context.aborted || !suggestions.length) return null;
            return {
              from: context.pos,
              filter: false,
              options: suggestions.map(item => ({
                label: item.label,
                suggestion: item,
                document: context.state.doc,
                position: context.pos,
                explicit: context.explicit,
                apply(editor, completion) {
                  if (!isCurrent(editor.state, completion)) return;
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
        diagnosticsField,
        Prec.high(keymap.of([
          ...completionKeymap.filter(binding => binding.key !== "Enter"),
          { key: "Tab", run: view => acceptCurrent(view) },
          { key: "Enter", run: view => acceptCurrent(view, true) },
        ])),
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
    setDiagnostics({ ranges, line }) {
      const doc = view.state.doc;
      const marks = new Map();
      for (const { from, to, message } of ranges) {
        if (from < 0 || from >= to || to > doc.length) continue;
        marks.set(`${from}:${to}`, Decoration.mark({
          class: "playground-error-mark", attributes: { title: message },
        }).range(from, to));
      }
      if (line > 0 && line <= doc.lines) {
        const { from } = doc.line(line);
        marks.set(`line:${line}`, Decoration.line({ class: "playground-error-line" }).range(from));
      }
      view.dispatch({ effects: showDiagnostics.of(Decoration.set([...marks.values()], true)) });
    },
    closeCompletion() { closeCompletion(view); },
    focus() { view.focus(); },
  };
}
