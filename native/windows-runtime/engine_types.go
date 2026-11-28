package main

type Status struct {
	State          string `json:"state"`
	Message        string `json:"message,omitempty"`
	StartedAt      int64  `json:"startedAt,omitempty"`
	TrafficBlocked bool   `json:"trafficBlocked,omitempty"`
}
type ConnectArgs struct {
	Config   string   `json:"config"`
	AppsMode string   `json:"appsMode"`
	Packages []string `json:"packages"`
}
