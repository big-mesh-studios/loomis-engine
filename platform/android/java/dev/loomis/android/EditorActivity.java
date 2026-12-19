package dev.loomis.android;

import android.app.NativeActivity;
import android.text.InputType;
import android.view.KeyEvent;
import android.view.ViewGroup;
import android.view.inputmethod.BaseInputConnection;
import android.view.inputmethod.EditorInfo;
import android.view.inputmethod.InputConnection;
import android.view.inputmethod.InputConnectionWrapper;
import android.view.inputmethod.InputMethodManager;
import android.widget.EditText;

/**
 * NativeActivity subclass that forwards soft-keyboard text commits and deletions to the
 * Loomis editor runtime. An invisible EditText overlay owns the IME InputConnection; the
 * runtime shows and hides the keyboard through the public methods below.
 */
public class EditorActivity extends NativeActivity {
    private static final String NATIVE_LIBRARY = "loomis_android";

    static {
        // NativeActivity loads its library through the NDK loader; loading it through the
        // class loader as well lets JNI resolve EditorActivity's native methods below.
        System.loadLibrary(NATIVE_LIBRARY);
    }

    private EditorInputProxy inputProxy;

    private static native void nativeCommitText(String text);
    private static native void nativeDeleteBackward(int count);

    public void showSoftKeyboard() {
        runOnUiThread(() -> {
            if (inputProxy == null) {
                inputProxy = new EditorInputProxy();
                inputProxy.setAlpha(0f);
                inputProxy.setPadding(0, 0, 0, 0);
                inputProxy.setInputType(InputType.TYPE_CLASS_TEXT
                        | InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS
                        | InputType.TYPE_TEXT_FLAG_MULTI_LINE);
                inputProxy.setImeOptions(EditorInfo.IME_ACTION_NONE
                        | EditorInfo.IME_FLAG_NO_EXTRACT_UI);
                addContentView(inputProxy, new ViewGroup.LayoutParams(1, 1));
            }
            inputProxy.requestFocus();
            InputMethodManager imm = (InputMethodManager) getSystemService(INPUT_METHOD_SERVICE);
            if (imm != null) {
                imm.restartInput(inputProxy);
                imm.showSoftInput(inputProxy, InputMethodManager.SHOW_IMPLICIT);
            }
        });
    }

    public void hideSoftKeyboard() {
        runOnUiThread(() -> {
            if (inputProxy == null) return;
            InputMethodManager imm = (InputMethodManager) getSystemService(INPUT_METHOD_SERVICE);
            if (imm != null) {
                imm.hideSoftInputFromWindow(inputProxy.getWindowToken(), 0);
            }
            inputProxy.clearFocus();
        });
    }

    private final class EditorInputProxy extends EditText {
        EditorInputProxy() {
            super(EditorActivity.this);
        }

        @Override
        public boolean onCheckIsTextEditor() {
            return true;
        }

        @Override
        public InputConnection onCreateInputConnection(EditorInfo outAttrs) {
            InputConnection base = super.onCreateInputConnection(outAttrs);
            if (base == null) {
                base = new BaseInputConnection(this, false);
            }
            return new InputConnectionWrapper(base, false) {
                @Override
                public boolean commitText(CharSequence text, int newCursorPosition) {
                    if (text != null && text.length() > 0) {
                        nativeCommitText(text.toString());
                    }
                    return true;
                }

                @Override
                public boolean setComposingText(CharSequence text, int newCursorPosition) {
                    return true;
                }

                @Override
                public boolean setComposingRegion(int start, int end) {
                    return true;
                }

                @Override
                public boolean finishComposingText() {
                    return true;
                }

                @Override
                public boolean deleteSurroundingText(int beforeLength, int afterLength) {
                    if (beforeLength > 0) {
                        nativeDeleteBackward(beforeLength);
                    }
                    return true;
                }

                @Override
                public boolean deleteSurroundingTextInCodePoints(int beforeLength, int afterLength) {
                    if (beforeLength > 0) {
                        nativeDeleteBackward(beforeLength);
                    }
                    return true;
                }

                @Override
                public boolean performEditorAction(int action) {
                    if (action != EditorInfo.IME_ACTION_NONE) {
                        nativeCommitText("\n");
                    }
                    return true;
                }

                @Override
                public boolean sendKeyEvent(KeyEvent event) {
                    final int action = event.getAction();
                    final int code = event.getKeyCode();
                    if (code == KeyEvent.KEYCODE_DEL) {
                        if (action == KeyEvent.ACTION_DOWN) {
                            nativeDeleteBackward(1);
                        }
                        return true;
                    }
                    if (code == KeyEvent.KEYCODE_ENTER || code == KeyEvent.KEYCODE_NUMPAD_ENTER) {
                        if (action == KeyEvent.ACTION_DOWN) {
                            nativeCommitText("\n");
                        }
                        return true;
                    }
                    if (action == KeyEvent.ACTION_DOWN) {
                        final int unicode = event.getUnicodeChar();
                        if (unicode >= 32) {
                            nativeCommitText(new String(Character.toChars(unicode)));
                            return true;
                        }
                    } else if (action == KeyEvent.ACTION_UP && event.getUnicodeChar() >= 32) {
                        return true;
                    }
                    return super.sendKeyEvent(event);
                }
            };
        }
    }
}
