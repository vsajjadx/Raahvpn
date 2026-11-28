package dev.raah.raah;

import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.net.ServerSocket;
import java.net.Socket;
import java.net.SocketTimeoutException;
import java.util.concurrent.atomic.AtomicBoolean;

/** Host-JVM regression against compiled production classes; no Android APIs or TUN. */
public final class ProbeSocketJvmCheck {
    public static void main(String[] args) throws Exception {
        AtomicBoolean exchanged = new AtomicBoolean();
        try (ServerSocket server = new ServerSocket(0, 1, InetAddress.getByName("127.0.0.1"));
             Socket client = new Socket()) {
            server.setSoTimeout(2000);
            Thread peer = new Thread(() -> {
                try (Socket socket = server.accept()) {
                    socket.setSoTimeout(2000);
                    if (socket.getInputStream().read() != 42) throw new AssertionError("Wrong request");
                    socket.getOutputStream().write(43);
                    exchanged.set(true);
                } catch (Exception e) { throw new RuntimeException(e); }
            });
            peer.start();
            AtomicBoolean protectedBeforeConnect = new AtomicBoolean();
            ProbeSockets.INSTANCE.protectControlSocket(client, socket -> {
                if (!socket.isBound() || !socket.getLocalAddress().isLoopbackAddress() || socket.isConnected()) {
                    throw new AssertionError("Protection needs a bound loopback socket before connect");
                }
                protectedBeforeConnect.set(true);
                return true;
            });
            if (!protectedBeforeConnect.get()) throw new AssertionError("Protection callback skipped");
            client.connect(new InetSocketAddress("127.0.0.1", server.getLocalPort()), 1000);
            client.setSoTimeout(2000);
            client.getOutputStream().write(42);
            if (client.getInputStream().read() != 43) throw new AssertionError("Wrong reply");
            peer.join(2500);
            if (peer.isAlive() || !exchanged.get()) throw new AssertionError("Loopback roundtrip failed");
        }
        try (Socket socket = new Socket()) {
            try {
                ProbeSockets.INSTANCE.protectControlSocket(socket, ignored -> false);
                throw new AssertionError("Protection failure must not continue");
            } catch (IllegalStateException expected) {
                if (socket.isConnected()) throw new AssertionError("Connected without protection");
            }
        }
        for (ProbeStage stage : ProbeStage.values()) {
            ProbeFailure error = ProbeErrors.INSTANCE.failure(stage, new Exception("secret-password private.example"));
            if (!error.getCode().startsWith("RD-") || error.getSafeMessage().contains("secret-password") ||
                    error.getSafeMessage().contains("private.example")) throw new AssertionError("Unsafe stage message");
        }
        if (!ProbeErrors.INSTANCE.failure(ProbeStage.HTTPS, new SocketTimeoutException()).getCode().equals("RD-TEST-TIMEOUT")) {
            throw new AssertionError("Timeout not distinguished");
        }
        for (int code : new int[]{401, 403, 404, 503, 504}) {
            ProbeFailure error = ProbeErrors.INSTANCE.httpStatus(code);
            if (!error.getSafeMessage().contains("RD-HTTP-" + code)) throw new AssertionError("Status lost");
            if (ProbeErrors.INSTANCE.failure(ProbeStage.RESPONSE, error) != error) throw new AssertionError("Status overwritten");
        }
        testAlternativeTarget("RD-HTTPS-CLOSED");
        testAlternativeTarget("RD-OUTBOUND-HEADER");
        testAlternativeTarget("RD-OUTBOUND-RESET");
        testAlternativeTarget("RD-OUTBOUND-CLOSED");
        testAlternativeTarget("RD-TEST-TIMEOUT");
        testNonRetryableErrors();
        System.out.println("PASS: bind before protection, loopback roundtrip, rejected protection stops, safe stages and HTTP statuses");
    }

    private static void testAlternativeTarget(String firstFailure) throws Exception {
        java.util.List<String> requests = new java.util.ArrayList<>();
        java.util.concurrent.atomic.AtomicReference<Throwable> peerFailure = new java.util.concurrent.atomic.AtomicReference<>();
        try (ServerSocket server = new ServerSocket(0, 2, InetAddress.getByName("127.0.0.1"))) {
            server.setSoTimeout(2000);
            Thread peer = new Thread(() -> {
                try {
                    for (int i=0;i<2;i++) {
                        try (Socket socket=server.accept()) {
                            socket.setSoTimeout(2000);
                            java.io.BufferedReader reader=new java.io.BufferedReader(new java.io.InputStreamReader(socket.getInputStream()));
                            requests.add(reader.readLine());
                            while(!reader.readLine().isEmpty()) {}
                            String body=i==0 ? firstFailure : "87";
                            String response="HTTP/1.0 "+(i==0?"503 Error":"200 OK")+"\r\nContent-Length: "+body.length()+"\r\n\r\n"+body;
                            socket.getOutputStream().write(response.getBytes(java.nio.charset.StandardCharsets.US_ASCII));
                        }
                    }
                } catch(Throwable t) {peerFailure.set(t);}
            });
            peer.start();
            try {
                int delay=ProbeTargets.INSTANCE.measure(url -> {
                    try(Socket socket=new Socket("127.0.0.1",server.getLocalPort())) {
                        socket.setSoTimeout(2000);
                        String path="/proxies/same-outbound/delay?url="+java.net.URLEncoder.encode(url,"UTF-8");
                        socket.getOutputStream().write(("GET "+path+" HTTP/1.0\r\nHost: localhost\r\n\r\n").getBytes(java.nio.charset.StandardCharsets.US_ASCII));
                        String response=new String(socket.getInputStream().readAllBytes(),java.nio.charset.StandardCharsets.US_ASCII);
                        String body=response.substring(response.indexOf("\r\n\r\n")+4);
                        if(response.startsWith("HTTP/1.0 503")) throw ProbeErrors.INSTANCE.coreCode(body);
                        return Integer.parseInt(body);
                    }
                });
                if(delay!=87) throw new AssertionError("Alternate target result missing");
                peer.join(2500);
                if(peer.isAlive()||peerFailure.get()!=null||requests.size()!=2) throw new AssertionError("Fallback fixture failed",peerFailure.get());
                if(!requests.get(0).contains("www.gstatic.com")||!requests.get(1).contains("www.cloudflare.com")) throw new AssertionError("Targets incorrect");
                for(String request:requests) if(!request.startsWith("GET /proxies/same-outbound/")) throw new AssertionError("Outbound changed");
            } finally {server.close();peer.join(2500);}
        }
    }

    private static void testNonRetryableErrors() throws Exception {
        for(String code:new String[]{"RD-OUTBOUND-REFUSED","RD-HTTPS-CERTIFICATE","RD-OUTBOUND-PIN"}) {
            java.util.concurrent.atomic.AtomicInteger attempts=new java.util.concurrent.atomic.AtomicInteger();
            try {
                ProbeTargets.INSTANCE.measure(url -> {attempts.incrementAndGet();throw ProbeErrors.INSTANCE.coreCode(code);});
                throw new AssertionError("Failure incorrectly succeeded");
            } catch(Exception expected) {
                if(!(expected instanceof ProbeFailure)||attempts.get()!=1) throw new AssertionError("Non-retriable failure retried: "+code,expected);
            }
        }
        if(ProbeErrors.INSTANCE.coreCode("RD-HTTPS-private.example")!=null) throw new AssertionError("Unrecognized core data accepted");
        System.out.println("PASS: alternate HTTPS target uses same outbound after HTTPS or header failure; other outbound failures do not retry; unknown codes rejected");
    }
}
