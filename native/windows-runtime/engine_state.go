package main

// Called under the engine mutex; an in-flight /version response must not
// resurrect a process after its waiter has observed termination.
func connectionReady(state string, processPresent bool, done <-chan struct{}) bool {
	if state != "connecting" || !processPresent || done == nil {
		return false
	}
	select {
	case <-done:
		return false
	default:
		return true
	}
}
