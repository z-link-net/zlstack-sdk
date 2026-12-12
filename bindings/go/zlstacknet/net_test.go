package zlstacknet

import "testing"

func TestListenerForAccept(t *testing.T) {
	first := &Listener{port: 8444}
	second := &Listener{port: 8445}
	listeners := map[uint64]*Listener{0x20540: first}
	if got := listenerForAccept(listeners, 0); got != nil {
		t.Fatal("empty accept notification must not create a connection")
	}
	if got := listenerForAccept(listeners, 0x20580); got != first {
		t.Fatal("single listener must accept a shard-specific tag")
	}
	listeners[0x30540] = second
	if got := listenerForAccept(listeners, 0x20580); got != nil {
		t.Fatal("ambiguous shard tag must fail closed")
	}
	if got := listenerForAccept(listeners, 0x30540); got != second {
		t.Fatal("exact listener tag must win")
	}
}
