package dev.sousbro.app

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ApkSignatureTest {
    private val release = "c89e10dc199d126f97509d6ffd3979702d33f4df9d7d9b43c14ab89e4a756440"
    private val other = "0000000000000000000000000000000000000000000000000000000000000001"

    @Test
    fun sha256OfKnownInput() {
        assertEquals(
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
            ApkSignature.sha256Hex("abc".toByteArray()),
        )
    }

    @Test
    fun sameSignerMatches() {
        assertTrue(ApkSignature.matches(listOf(release), listOf(release)))
    }

    @Test
    fun certificateMismatchIsRejected() {
        assertFalse(ApkSignature.matches(listOf(release), listOf(other)))
        // An extra signer, or a missing one, is a mismatch too.
        assertFalse(ApkSignature.matches(listOf(release), listOf(release, other)))
        assertFalse(ApkSignature.matches(listOf(release, other), listOf(release)))
    }

    @Test
    fun unsignedOrUnreadableNeverMatches() {
        assertFalse(ApkSignature.matches(listOf(release), emptyList()))
        assertFalse(ApkSignature.matches(emptyList(), emptyList()))
    }
}
