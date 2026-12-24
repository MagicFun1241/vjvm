import java.nio.charset.StandardCharsets;

public class JCharset {
	public static void main(String[] args) throws Exception {
		String s = "caf\u00e9";
		byte[] u8 = s.getBytes(StandardCharsets.UTF_8);
		System.out.println(u8.length);
		String back = new String(u8, StandardCharsets.UTF_8);
		System.out.println(back.equals(s));
		byte[] l1 = s.getBytes(StandardCharsets.ISO_8859_1);
		System.out.println(l1.length);
		String r1 = new String(l1, StandardCharsets.ISO_8859_1);
		System.out.println(r1.equals(s));
		byte[] u16 = s.getBytes(StandardCharsets.UTF_16);
		System.out.println(u16.length);
		String r16 = new String(u16, StandardCharsets.UTF_16);
		System.out.println(r16.equals(s));
		System.out.println(new String(u8, "UTF-8").equals(s));
	}
}
