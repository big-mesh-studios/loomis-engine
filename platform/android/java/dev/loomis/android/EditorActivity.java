package dev.loomis.android;

import android.app.NativeActivity;
import android.content.ContentResolver;
import android.content.Intent;
import android.content.pm.ActivityInfo;
import android.content.res.Configuration;
import android.database.Cursor;
import android.graphics.Insets;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.provider.DocumentsContract;
import android.text.InputType;
import android.util.Log;
import android.view.DisplayCutout;
import android.view.KeyEvent;
import android.view.View;
import android.view.ViewGroup;
import android.view.WindowInsets;
import android.view.inputmethod.BaseInputConnection;
import android.view.inputmethod.EditorInfo;
import android.view.inputmethod.InputConnection;
import android.view.inputmethod.InputConnectionWrapper;
import android.view.inputmethod.InputMethodManager;
import android.widget.EditText;

import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

/**
 * NativeActivity subclass that forwards soft-keyboard text commits and deletions to the
 * Loomis editor runtime. An invisible EditText overlay owns the IME InputConnection; the
 * runtime shows and hides the keyboard through the public methods below.
 */
public class EditorActivity extends NativeActivity {
    private static final String NATIVE_LIBRARY = "loomis_android";
    private static final String TAG = "LoomisEditor";
    private static final String PREFS = "loomis_editor";
    private static final String PREF_PROJECT_TREE_URI = "project_tree_uri";
    private static final int REQUEST_OPEN_PROJECT_FOLDER = 4201;
    private static final String[] CHILD_PROJECTION = {
            DocumentsContract.Document.COLUMN_DOCUMENT_ID,
            DocumentsContract.Document.COLUMN_DISPLAY_NAME,
            DocumentsContract.Document.COLUMN_MIME_TYPE,
    };

    static {
        // NativeActivity loads its library through the NDK loader; loading it through the
        // class loader as well lets JNI resolve EditorActivity's native methods below.
        System.loadLibrary(NATIVE_LIBRARY);
    }

    private EditorInputProxy inputProxy;
    private volatile Uri projectTreeUri;
    private final ExecutorService projectSyncExecutor = Executors.newSingleThreadExecutor();

    private static native void nativeCommitText(String text);
    private static native void nativeDeleteBackward(int count);
    private static native void nativeProjectFolderReady(String path);
    private static native void nativeProjectFolderFailed(String message);
    private static native void nativeProjectFolderCancelled();
    private static native void nativeSystemInsets(int left, int top, int right, int bottom);

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        String storedTreeUri = getSharedPreferences(PREFS, MODE_PRIVATE).getString(PREF_PROJECT_TREE_URI, null);
        if (storedTreeUri != null && new File(getFilesDir(), "opened_project/loomis.project").isFile()) {
            projectTreeUri = Uri.parse(storedTreeUri);
        }
        final View decor = getWindow().getDecorView();
        if (Build.VERSION.SDK_INT >= 30) {
            getWindow().setDecorFitsSystemWindows(false);
        } else {
            decor.setSystemUiVisibility(
                    View.SYSTEM_UI_FLAG_LAYOUT_STABLE
                            | View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION
                            | View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN);
        }
        decor.setOnApplyWindowInsetsListener((view, insets) -> {
            int left;
            int top;
            int right;
            int bottom;
            if (Build.VERSION.SDK_INT >= 30) {
                Insets bars = insets.getInsets(
                        WindowInsets.Type.systemBars() | WindowInsets.Type.displayCutout());
                Insets ime = insets.getInsets(WindowInsets.Type.ime());
                left = bars.left;
                top = bars.top;
                right = bars.right;
                bottom = Math.max(bars.bottom, ime.bottom);
            } else {
                left = insets.getSystemWindowInsetLeft();
                top = insets.getSystemWindowInsetTop();
                right = insets.getSystemWindowInsetRight();
                bottom = insets.getSystemWindowInsetBottom();
                if (Build.VERSION.SDK_INT >= 28) {
                    DisplayCutout cutout = insets.getDisplayCutout();
                    if (cutout != null) {
                        left = Math.max(left, cutout.getSafeInsetLeft());
                        top = Math.max(top, cutout.getSafeInsetTop());
                        right = Math.max(right, cutout.getSafeInsetRight());
                        bottom = Math.max(bottom, cutout.getSafeInsetBottom());
                    }
                }
            }
            nativeSystemInsets(Math.max(0, left), Math.max(0, top),
                    Math.max(0, right), Math.max(0, bottom));
            return insets;
        });
        requestSystemInsets();
    }

    @Override
    protected void onResume() {
        super.onResume();
        requestSystemInsets();
    }

    @Override
    public void onConfigurationChanged(Configuration newConfig) {
        super.onConfigurationChanged(newConfig);
        requestSystemInsets();
    }

    @Override
    public void onWindowFocusChanged(boolean hasFocus) {
        super.onWindowFocusChanged(hasFocus);
        if (hasFocus) requestSystemInsets();
    }

    private void requestSystemInsets() {
        final View decor = getWindow().getDecorView();
        decor.post(decor::requestApplyInsets);
    }

    /**
     * Opens the Storage Access Framework tree picker. The selected folder is copied into
     * app-private storage so the native runtime can read and save it with ordinary file APIs.
     */
    public void openProjectFolderPicker() {
        runOnUiThread(() -> {
            Intent intent = new Intent(Intent.ACTION_OPEN_DOCUMENT_TREE);
            intent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION
                    | Intent.FLAG_GRANT_WRITE_URI_PERMISSION
                    | Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION);
            try {
                startActivityForResult(intent, REQUEST_OPEN_PROJECT_FOLDER);
            } catch (Exception error) {
                String message = error.getMessage();
                nativeProjectFolderFailed(message == null || message.isEmpty()
                        ? error.getClass().getSimpleName() : message);
            }
        });
    }

    @Override
    protected void onActivityResult(int requestCode, int resultCode, Intent data) {
        super.onActivityResult(requestCode, resultCode, data);
        if (requestCode != REQUEST_OPEN_PROJECT_FOLDER) return;
        if (resultCode != RESULT_OK || data == null || data.getData() == null) {
            nativeProjectFolderCancelled();
            return;
        }
        final Uri treeUri = data.getData();
        final int takeFlags = data.getFlags()
                & (Intent.FLAG_GRANT_READ_URI_PERMISSION | Intent.FLAG_GRANT_WRITE_URI_PERMISSION);
        new Thread(() -> {
            File staging = new File(getFilesDir(), "opened_project.tmp");
            try {
                copyProjectTree(treeUri, staging);
                if (!new File(staging, "loomis.project").isFile()) {
                    throw new IOException("Selected folder has no loomis.project");
                }
                File target = new File(getFilesDir(), "opened_project");
                deleteRecursively(target);
                if (!staging.renameTo(target)) {
                    throw new IOException("Cannot activate project folder");
                }
                projectTreeUri = treeUri;
                try {
                    getContentResolver().takePersistableUriPermission(treeUri, takeFlags);
                } catch (Exception ignored) {
                    // Some providers grant write access for this activity lifetime only.
                }
                getSharedPreferences(PREFS, MODE_PRIVATE).edit()
                        .putString(PREF_PROJECT_TREE_URI, treeUri.toString())
                        .apply();
                nativeProjectFolderReady(target.getAbsolutePath());
            } catch (Exception error) {
                deleteRecursively(staging);
                String message = error.getMessage();
                nativeProjectFolderFailed(message == null || message.isEmpty()
                        ? error.getClass().getSimpleName() : message);
            }
        }, "loomis-project-import").start();
    }

    @Override
    protected void onDestroy() {
        super.onDestroy();
        projectSyncExecutor.shutdown();
    }

    /**
     * Called from the native runtime after a project file is written into app-private
     * storage. Mirrors that one file back into the user's selected Storage Access Framework
     * folder so saves actually update the folder instead of only the local import copy.
     */
    public void onProjectFileWritten(final String relativePath) {
        final Uri treeUri = projectTreeUri;
        if (treeUri == null || relativePath == null || relativePath.isEmpty()) return;
        try {
            projectSyncExecutor.execute(() -> {
                try {
                    syncProjectFileToTree(treeUri, relativePath);
                } catch (Exception error) {
                    Log.w(TAG, "Project folder sync failed for " + relativePath, error);
                }
            });
        } catch (Exception error) {
            Log.w(TAG, "Project folder sync queue failed for " + relativePath, error);
        }
    }

    private void syncProjectFileToTree(Uri treeUri, String relativePath) throws IOException {
        String normalized = relativePath.replace('\\', '/');
        if (normalized.startsWith("/")) throw new IOException("Invalid project path");
        String[] parts = normalized.split("/", -1);
        if (parts.length == 0) return;
        for (String part : parts) {
            if (part.isEmpty() || part.equals(".") || part.equals("..")) {
                throw new IOException("Invalid project path " + relativePath);
            }
        }
        File projectRoot = new File(getFilesDir(), "opened_project");
        File source = new File(projectRoot, normalized);
        String rootPath = projectRoot.getCanonicalPath();
        String sourcePath = source.getCanonicalPath();
        if (!sourcePath.startsWith(rootPath + File.separator)) {
            throw new IOException("Project path escapes storage root");
        }
        if (!source.isFile()) return;

        ContentResolver resolver = getContentResolver();
        String parentId = DocumentsContract.getTreeDocumentId(treeUri);
        for (int i = 0; i < parts.length - 1; i++) {
            parentId = resolveChildDocumentId(treeUri, parentId, parts[i],
                    DocumentsContract.Document.MIME_TYPE_DIR, true);
        }
        String fileName = parts[parts.length - 1];
        String documentId = resolveChildDocumentId(treeUri, parentId, fileName,
                guessMimeType(fileName), false);
        Uri documentUri = DocumentsContract.buildDocumentUriUsingTree(treeUri, documentId);
        OutputStream output = openTruncatingOutputStream(resolver, documentUri);
        try (InputStream input = new FileInputStream(source)) {
            byte[] buffer = new byte[64 * 1024];
            int count;
            while ((count = input.read(buffer)) != -1) {
                output.write(buffer, 0, count);
            }
        } finally {
            output.close();
        }
    }

    private String resolveChildDocumentId(Uri treeUri, String parentDocumentId, String displayName,
            String mimeType, boolean directory) throws IOException {
        Uri childrenUri = DocumentsContract.buildChildDocumentsUriUsingTree(treeUri, parentDocumentId);
        ContentResolver resolver = getContentResolver();
        Cursor cursor = resolver.query(childrenUri, CHILD_PROJECTION, null, null, null);
        if (cursor != null) {
            try {
                while (cursor.moveToNext()) {
                    String documentId = cursor.getString(0);
                    String name = cursor.getString(1);
                    String childMime = cursor.getString(2);
                    if (documentId == null || !displayName.equals(name)) continue;
                    boolean childIsDirectory = DocumentsContract.Document.MIME_TYPE_DIR.equals(childMime);
                    if (childIsDirectory == directory) return documentId;
                }
            } finally {
                cursor.close();
            }
        }
        Uri parentUri = DocumentsContract.buildDocumentUriUsingTree(treeUri, parentDocumentId);
        String createMime = directory ? DocumentsContract.Document.MIME_TYPE_DIR : mimeType;
        Uri created = DocumentsContract.createDocument(resolver, parentUri, createMime, displayName);
        if (created == null) throw new IOException("Cannot create " + displayName);
        return DocumentsContract.getDocumentId(created);
    }

    private static OutputStream openTruncatingOutputStream(ContentResolver resolver, Uri uri)
            throws IOException {
        try {
            OutputStream output = resolver.openOutputStream(uri, "wt");
            if (output != null) return output;
        } catch (Exception ignored) {
            // Fall back to "w" for providers that reject the truncate mode flag.
        }
        OutputStream output = resolver.openOutputStream(uri, "w");
        if (output == null) throw new IOException("Cannot open project file for writing");
        return output;
    }

    private static String guessMimeType(String fileName) {
        String lower = fileName.toLowerCase();
        if (lower.endsWith(".png")) return "image/png";
        if (lower.endsWith(".luau") || lower.endsWith(".lua") || lower.endsWith(".scene")
                || lower.endsWith(".project") || lower.endsWith(".ldschema")
                || lower.endsWith(".ldata") || lower.endsWith(".lscenario")
                || lower.endsWith(".lstiles") || lower.endsWith(".ltmap")
                || lower.endsWith(".llevel") || lower.endsWith(".lprefab")
                || lower.endsWith(".lmdef") || lower.endsWith(".txt")) {
            return "text/plain";
        }
        return "application/octet-stream";
    }

    private void copyProjectTree(Uri treeUri, File targetRoot) throws IOException {
        deleteRecursively(targetRoot);
        if (!targetRoot.mkdirs() && !targetRoot.isDirectory()) {
            throw new IOException("Cannot create project storage directory");
        }
        String rootDocumentId = DocumentsContract.getTreeDocumentId(treeUri);
        copyProjectChildren(treeUri, rootDocumentId, targetRoot);
    }

    private void copyProjectChildren(Uri treeUri, String parentDocumentId, File targetDir)
            throws IOException {
        Uri childrenUri = DocumentsContract.buildChildDocumentsUriUsingTree(treeUri, parentDocumentId);
        ContentResolver resolver = getContentResolver();
        Cursor cursor = resolver.query(childrenUri, CHILD_PROJECTION, null, null, null);
        if (cursor == null) throw new IOException("Cannot list selected folder");
        try {
            while (cursor.moveToNext()) {
                String documentId = cursor.getString(0);
                String name = cursor.getString(1);
                String mimeType = cursor.getString(2);
                if (documentId == null || name == null || name.isEmpty()) continue;
                if (name.equals(".") || name.equals("..")) continue;
                if (name.indexOf('/') >= 0 || name.indexOf('\\') >= 0) continue;
                if (DocumentsContract.Document.MIME_TYPE_DIR.equals(mimeType)) {
                    File childDir = new File(targetDir, name);
                    if (!childDir.mkdirs() && !childDir.isDirectory()) {
                        throw new IOException("Cannot create folder " + name);
                    }
                    copyProjectChildren(treeUri, documentId, childDir);
                } else {
                    Uri documentUri = DocumentsContract.buildDocumentUriUsingTree(treeUri, documentId);
                    File destination = new File(targetDir, name);
                    try (InputStream input = resolver.openInputStream(documentUri);
                         OutputStream output = new FileOutputStream(destination)) {
                        if (input == null) throw new IOException("Cannot read " + name);
                        byte[] buffer = new byte[64 * 1024];
                        int count;
                        while ((count = input.read(buffer)) != -1) {
                            output.write(buffer, 0, count);
                        }
                    }
                }
            }
        } finally {
            cursor.close();
        }
    }

    private static void deleteRecursively(File file) {
        if (file == null || !file.exists()) return;
        File[] children = file.listFiles();
        if (children != null) {
            for (File child : children) deleteRecursively(child);
        }
        if (!file.delete()) file.deleteOnExit();
    }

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

    public void enterFullscreenLandscape() {
        runOnUiThread(() -> setRequestedOrientation(ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE));
    }

    public void exitFullscreenLandscape() {
        runOnUiThread(() -> setRequestedOrientation(ActivityInfo.SCREEN_ORIENTATION_FULL_USER));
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
