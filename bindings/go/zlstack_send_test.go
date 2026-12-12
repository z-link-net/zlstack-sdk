package zlstack

import (
	"errors"
	"testing"
)

func TestSendWithProgressPreservesBackpressuredPrefix(t *testing.T) {
	var sent []byte
	var blocked bool
	send := func(data []byte) (int, error) {
		if len(sent) == 0 {
			sent = append(sent, data[:3]...)
			return 3, nil
		}
		if !blocked {
			blocked = true
			return 0, ErrWouldBlock
		}
		sent = append(sent, data...)
		return len(data), nil
	}
	payload := []byte("abcdef")
	n, err := sendWithProgress(payload, send)
	if n != 3 || !errors.Is(err, ErrWouldBlock) {
		t.Fatalf("first send returned (%d, %v)", n, err)
	}
	rest, err := sendWithProgress(payload[n:], send)
	if rest != 3 || err != nil || string(sent) != string(payload) {
		t.Fatalf("resumed send returned (%d, %v), committed %q", rest, err, sent)
	}
}

func TestWithBytesHoldsLeaseAgainstRelease(t *testing.T) {
	buffer := &TxBuffer{}
	buffer.WithBytes(func(data []byte) {
		if data != nil {
			t.Fatal("empty buffer unexpectedly returned a view")
		}
		if buffer.mu.TryLock() {
			buffer.mu.Unlock()
			t.Fatal("release could run during the borrow")
		}
	})
	buffer.Release()
}
