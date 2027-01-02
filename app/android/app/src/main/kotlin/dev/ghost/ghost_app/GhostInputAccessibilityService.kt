package dev.ghost.ghost_app

import android.accessibilityservice.AccessibilityService
import android.content.ClipData
import android.content.ClipDescription
import android.content.ClipboardManager
import android.content.Context
import android.media.AudioManager
import android.os.Build
import android.os.Bundle
import android.os.PersistableBundle
import android.provider.Settings
import android.view.KeyEvent
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import java.util.ArrayDeque

class GhostInputAccessibilityService : AccessibilityService() {
    companion object {
        @Volatile
        var instance: GhostInputAccessibilityService? = null

        fun isServiceEnabled(context: Context): Boolean {
            if (instance != null) return true
            val enabled = Settings.Secure.getString(
                context.contentResolver,
                Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES
            ) ?: return false
            val fullName = "${context.packageName}/${GhostInputAccessibilityService::class.java.name}"
            val shortName = "${context.packageName}/.GhostInputAccessibilityService"
            return enabled.split(':').any { it.equals(fullName, ignoreCase = true) || it.equals(shortName, ignoreCase = true) }
        }

        fun dispatchConsumerKey(context: Context, usageId: Int): Pair<Boolean, String> {
            val am = context.getSystemService(Context.AUDIO_SERVICE) as? AudioManager
                ?: return false to "AudioManager unavailable"
            return when (usageId) {
                0x00CD -> {
                    sendMediaKey(am, KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE)
                    true to "Play/Pause sent"
                }
                0x00B5 -> {
                    sendMediaKey(am, KeyEvent.KEYCODE_MEDIA_NEXT)
                    true to "Next track sent"
                }
                0x00B6 -> {
                    sendMediaKey(am, KeyEvent.KEYCODE_MEDIA_PREVIOUS)
                    true to "Previous track sent"
                }
                0x00B7 -> {
                    sendMediaKey(am, KeyEvent.KEYCODE_MEDIA_STOP)
                    true to "Stop sent"
                }
                0x00E9 -> {
                    am.adjustStreamVolume(AudioManager.STREAM_MUSIC, AudioManager.ADJUST_RAISE, AudioManager.FLAG_SHOW_UI)
                    true to "Volume up"
                }
                0x00EA -> {
                    am.adjustStreamVolume(AudioManager.STREAM_MUSIC, AudioManager.ADJUST_LOWER, AudioManager.FLAG_SHOW_UI)
                    true to "Volume down"
                }
                0x00E2 -> {
                    val dir = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                        AudioManager.ADJUST_TOGGLE_MUTE
                    } else {
                        @Suppress("DEPRECATION")
                        AudioManager.ADJUST_MUTE
                    }
                    am.adjustStreamVolume(AudioManager.STREAM_MUSIC, dir, AudioManager.FLAG_SHOW_UI)
                    true to "Mute toggled"
                }
                else -> false to "Unsupported media key 0x${usageId.toString(16)}"
            }
        }

        private fun sendMediaKey(am: AudioManager, keyCode: Int) {
            am.dispatchMediaKeyEvent(KeyEvent(KeyEvent.ACTION_DOWN, keyCode))
            am.dispatchMediaKeyEvent(KeyEvent(KeyEvent.ACTION_UP, keyCode))
        }
    }

    override fun onServiceConnected() {
        super.onServiceConnected()
        instance = this
    }

    override fun onUnbind(intent: android.content.Intent?): Boolean {
        if (instance === this) {
            instance = null
        }
        return super.onUnbind(intent)
    }

    override fun onDestroy() {
        if (instance === this) {
            instance = null
        }
        super.onDestroy()
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {
        // Deliberately unused: GHOST never reads or logs screen content.
    }

    override fun onInterrupt() {
        // No-op.
    }

    private fun findFocusedEditableNode(): AccessibilityNodeInfo? {
        val focused = findFocus(AccessibilityNodeInfo.FOCUS_INPUT)
        if (focused != null && focused.isEditable) {
            return focused
        }
        rootInActiveWindow?.let { root ->
            findEditableInTree(root)?.let { return it }
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.LOLLIPOP) {
            for (win in windows) {
                val root = win.root ?: continue
                findEditableInTree(root)?.let { return it }
            }
        }
        return null
    }

    private fun findEditableInTree(root: AccessibilityNodeInfo): AccessibilityNodeInfo? {
        val queue = ArrayDeque<AccessibilityNodeInfo>()
        queue.add(root)
        while (queue.isNotEmpty()) {
            val node = queue.removeFirst()
            if (node.isFocused && node.isEditable) {
                return node
            }
            for (i in 0 until node.childCount) {
                node.getChild(i)?.let { queue.add(it) }
            }
        }
        return null
    }

    fun typeText(text: String, pressEnter: Boolean): Pair<Boolean, String> {
        val node = findFocusedEditableNode()
            ?: return false to "Focus a text field on Android first"

        if (text.isNotEmpty()) {
            val inserted = insertTextIntoNode(node, text)
            if (!inserted) {
                val pasted = pasteTextIntoNode(node, text)
                if (!pasted) {
                    return false to "Could not insert text into focused field"
                }
            }
        }

        if (pressEnter) {
            triggerEnter(node)
        }
        return true to "Typed on Android"
    }

    private fun readExistingText(node: AccessibilityNodeInfo): String {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && node.isShowingHintText) {
            return ""
        }
        return node.text?.toString() ?: ""
    }

    private fun insertTextIntoNode(node: AccessibilityNodeInfo, text: String): Boolean {
        val existing = readExistingText(node)
        val rawStart = node.textSelectionStart
        val rawEnd = node.textSelectionEnd
        val hasValidSelection = rawStart >= 0 && rawEnd >= 0 && rawStart <= existing.length && rawEnd <= existing.length
        val selStart = if (hasValidSelection) minOf(rawStart, rawEnd) else existing.length
        val selEnd = if (hasValidSelection) maxOf(rawStart, rawEnd) else existing.length
        val updated = existing.substring(0, selStart) + text + existing.substring(selEnd)
        val newCursor = selStart + text.length

        val args = Bundle().apply {
            putCharSequence(AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, updated)
        }
        val ok = node.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, args)
        if (ok) {
            val selArgs = Bundle().apply {
                putInt(AccessibilityNodeInfo.ACTION_ARGUMENT_SELECTION_START_INT, newCursor)
                putInt(AccessibilityNodeInfo.ACTION_ARGUMENT_SELECTION_END_INT, newCursor)
            }
            node.performAction(AccessibilityNodeInfo.ACTION_SET_SELECTION, selArgs)
        }
        return ok
    }

    private fun pasteTextIntoNode(node: AccessibilityNodeInfo, text: String): Boolean {
        val cm = getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager ?: return false
        val clip = ClipData.newPlainText("GHOST", text)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            clip.description.extras = PersistableBundle().apply {
                putBoolean(ClipDescription.EXTRA_IS_SENSITIVE, true)
            }
        }
        cm.setPrimaryClip(clip)
        return node.performAction(AccessibilityNodeInfo.ACTION_PASTE)
    }

    private fun triggerEnter(node: AccessibilityNodeInfo) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            node.performAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_IME_ENTER.id)
        }
    }

    private fun performBackspace(node: AccessibilityNodeInfo) {
        val existing = readExistingText(node)
        if (existing.isEmpty()) return
        val rawStart = node.textSelectionStart
        val rawEnd = node.textSelectionEnd
        val hasValid = rawStart >= 0 && rawEnd >= 0 && rawStart <= existing.length && rawEnd <= existing.length
        val selStart = if (hasValid) minOf(rawStart, rawEnd) else existing.length
        val selEnd = if (hasValid) maxOf(rawStart, rawEnd) else existing.length
        val (delStart, delEnd) = if (selStart != selEnd) {
            selStart to selEnd
        } else if (selStart > 0) {
            (selStart - 1) to selStart
        } else {
            return
        }
        val updated = existing.substring(0, delStart) + existing.substring(delEnd)
        val args = Bundle().apply {
            putCharSequence(AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, updated)
        }
        if (node.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, args)) {
            val selArgs = Bundle().apply {
                putInt(AccessibilityNodeInfo.ACTION_ARGUMENT_SELECTION_START_INT, delStart)
                putInt(AccessibilityNodeInfo.ACTION_ARGUMENT_SELECTION_END_INT, delStart)
            }
            node.performAction(AccessibilityNodeInfo.ACTION_SET_SELECTION, selArgs)
        }
    }

    fun executeKeystrokes(pairs: List<Pair<Int, Int>>): Pair<Boolean, String> {
        val buf = StringBuilder()

        fun flushBuffer(): Pair<Boolean, String>? {
            if (buf.isEmpty()) return null
            val res = typeText(buf.toString(), false)
            buf.setLength(0)
            return if (res.first) null else res
        }

        for ((mod, key) in pairs) {
            if (mod == 0xFF) continue // Pause marker
            val ch = hidUsToChar(mod, key)
            if (ch != null) {
                buf.append(ch)
                continue
            }
            flushBuffer()?.let { return it }

            when (key) {
                0x28 -> {
                    val node = findFocusedEditableNode()
                    if (node != null) {
                        triggerEnter(node)
                    } else {
                        return false to "Focus a text field on Android first"
                    }
                }
                0x2A -> {
                    val node = findFocusedEditableNode()
                    if (node != null) {
                        performBackspace(node)
                    }
                }
                0x29 -> {
                    performGlobalAction(GLOBAL_ACTION_BACK)
                }
                0x2B -> {
                    val node = findFocusedEditableNode()
                    if (node != null) {
                        val next = node.focusSearch(android.view.View.FOCUS_DOWN)
                            ?: node.focusSearch(android.view.View.FOCUS_FORWARD)
                        if (next != null) {
                            next.performAction(AccessibilityNodeInfo.ACTION_FOCUS)
                        } else {
                            insertTextIntoNode(node, "\t")
                        }
                    }
                }
                0x0F -> {
                    // Win+L / home shortcut fallback
                    if ((mod and 0x08) != 0) {
                        performGlobalAction(GLOBAL_ACTION_LOCK_SCREEN)
                    }
                }
            }
        }
        flushBuffer()?.let { return it }
        return true to "Typed on Android"
    }

    private fun hidUsToChar(mod: Int, key: Int): Char? {
        if ((mod and (0x01 or 0x04 or 0x08 or 0x10 or 0x40 or 0x80)) != 0) {
            return null
        }
        val shift = (mod and (0x02 or 0x20)) != 0
        if (key in 0x04..0x1D) {
            val base = ('a'.code + (key - 0x04)).toChar()
            return if (shift) base.uppercaseChar() else base
        }
        return when (key) {
            0x1E -> if (shift) '!' else '1'
            0x1F -> if (shift) '@' else '2'
            0x20 -> if (shift) '#' else '3'
            0x21 -> if (shift) '$' else '4'
            0x22 -> if (shift) '%' else '5'
            0x23 -> if (shift) '^' else '6'
            0x24 -> if (shift) '&' else '7'
            0x25 -> if (shift) '*' else '8'
            0x26 -> if (shift) '(' else '9'
            0x27 -> if (shift) ')' else '0'
            0x2C -> ' '
            0x2D -> if (shift) '_' else '-'
            0x2E -> if (shift) '+' else '='
            0x2F -> if (shift) '{' else '['
            0x30 -> if (shift) '}' else ']'
            0x31 -> if (shift) '|' else '\\'
            0x33 -> if (shift) ':' else ';'
            0x34 -> if (shift) '"' else '\''
            0x35 -> if (shift) '~' else '`'
            0x36 -> if (shift) '<' else ','
            0x37 -> if (shift) '>' else '.'
            0x38 -> if (shift) '?' else '/'
            else -> null
        }
    }
}
