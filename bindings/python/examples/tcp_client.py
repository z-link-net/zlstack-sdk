import sys
import os
sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))

from zlstack import Zlstack, EVENT_ACCEPT_READY, EVENT_RECV_READY, EVENT_CLOSED
import time

def main():
    sdk = Zlstack()
    
    print("Initializing zlstack-sdk client...")
    err = sdk.init(workers=1)
    print(f"Init result: {err} (initialized: {sdk.is_initialized()})")
        
    poller = sdk.poller_create()
    print("Poller created successfully")
    
    try:
        err, events = sdk.poll_events(poller, max_events=16, timeout_us=10000)
        print(f"Polled {len(events)} events (err={err})")
    finally:
        sdk.poller_destroy(poller)
        sdk.destroy()
        print("SDK cleaned up successfully")

if __name__ == "__main__":
    main()
