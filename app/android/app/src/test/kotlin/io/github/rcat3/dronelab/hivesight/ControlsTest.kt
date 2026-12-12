package io.github.rcat3.dronelab.hivesight

import android.view.KeyEvent
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class ControlsTest {
    @Test fun parseOfNothingIsTheDefaults() {
        assertEquals(Controls.defaults, Controls.parse(null))
        assertEquals(Controls.defaults, Controls.parse("garbage"))
    }

    @Test fun roundTrips() {
        val m = Controls.defaults + (ButtonIntent.MENU to setOf(5, 6))
        assertEquals(m, Controls.parse(Controls.toJson(m)))
    }

    @Test fun anIntentLeftOutKeepsItsDefault() {
        val m = Controls.parse("""{"CONFIRM":[30]}""")
        assertEquals(setOf(30), m.getValue(ButtonIntent.CONFIRM))
        assertEquals(Controls.defaults.getValue(ButtonIntent.RIGHT), m.getValue(ButtonIntent.RIGHT))
    }

    @Test fun phoneKeysAreNeverStored() {
        val m = Controls.parse("""{"CONFIRM":[${KeyEvent.KEYCODE_BACK}, 30]}""")
        assertEquals(setOf(30), m.getValue(ButtonIntent.CONFIRM))
        assertTrue(Controls.reserved(KeyEvent.KEYCODE_HOME))
    }

    @Test fun stopHasNoButtonUntilOneIsPicked() {
        assertEquals(emptySet<Int>(), Controls.parse(null).getValue(ButtonIntent.STOP))
        val m = Controls.parse(Controls.toJson(Controls.defaults + (ButtonIntent.STOP to setOf(KeyEvent.KEYCODE_BUTTON_SELECT))))
        assertEquals(setOf(KeyEvent.KEYCODE_BUTTON_SELECT), m.getValue(ButtonIntent.STOP))
        assertEquals(0, Controls.menuKey(ButtonIntent.STOP))
    }
}
