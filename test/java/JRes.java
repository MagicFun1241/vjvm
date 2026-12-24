import java.io.*;
import java.net.URL;
import java.net.URLClassLoader;

public class JRes {
    public static void main(String[] args) throws Exception {
        // fixture-managed resource dir (deterministic from any cwd)
        File dir = new File("jres_res");
        dir.mkdirs();
        FileOutputStream out = new FileOutputStream(new File(dir, "res_a.txt"));
        out.write("hello-resource".getBytes());
        out.close();

        // platform classpath resource (test/classes/res_a.txt)
        InputStream in = JRes.class.getClassLoader().getResourceAsStream("res_a.txt");
        byte[] buf = new byte[64];
        int n = in.read(buf);
        System.out.println(new String(buf, 0, n));
        in.close();

        // Class-relative + absolute lookups
        InputStream in2 = JRes.class.getResourceAsStream("res_a.txt");
        System.out.println(in2 != null);
        InputStream in3 = JRes.class.getResourceAsStream("/res_a.txt");
        System.out.println(in3 != null);

        // URLClassLoader over the fixture dir
        URLClassLoader ucl = new URLClassLoader(new URL[]{ new File("jres_res").toURL() });
        InputStream in4 = ucl.getResourceAsStream("res_a.txt");
        byte[] buf2 = new byte[64];
        int n2 = in4.read(buf2);
        System.out.println(new String(buf2, 0, n2));

        // URL parsing
        URL u = new URL("https://example.com:8443/path/x?q=1#frag");
        System.out.println(u.getProtocol() + " " + u.getHost() + " " + u.getPort() + " " + u.getPath() + " " + u.getQuery() + " " + u.getRef());
        System.out.println(u.toExternalForm());
    }
}
