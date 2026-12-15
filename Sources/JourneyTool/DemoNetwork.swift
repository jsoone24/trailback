import Foundation

enum DemoNetwork {
    static func write(to root: URL) throws {
        let xml = """
        <osm version='0.6' generator='Journey synthetic fixture'>
        <node id='1' lat='37' lon='127'/><node id='2' lat='37' lon='127.004'/><node id='3' lat='37.004' lon='127.004'/>
        <node id='4' lat='37.004' lon='127'/><node id='5' lat='37.002' lon='127.002'/><node id='6' lat='37.006' lon='127.004'/>
        <way id='10'><nd ref='1'/><nd ref='2'/><tag k='highway' v='residential'/><tag k='oneway' v='yes'/><tag k='maxspeed' v='30'/></way>
        <way id='11'><nd ref='2'/><nd ref='3'/><tag k='highway' v='residential'/></way>
        <way id='12'><nd ref='1'/><nd ref='4'/><nd ref='3'/><tag k='highway' v='residential'/></way>
        <way id='13'><nd ref='1'/><nd ref='5'/><nd ref='3'/><tag k='highway' v='steps'/></way>
        <way id='14'><nd ref='2'/><nd ref='6'/><nd ref='3'/><tag k='highway' v='residential'/></way></osm>
        """
        try Data(xml.utf8).write(to: root.appendingPathComponent("Synthetic-network.osm"), options: .withoutOverwriting)
        let gpx = """
        <gpx creator='Journey synthetic fixture'><trk><trkseg>
        <trkpt lat='37.00002' lon='127.002'><time>2026-06-14T00:00:00Z</time></trkpt>
        <trkpt lat='37.001' lon='127.00402'><time>2026-06-14T00:03:00Z</time></trkpt>
        <trkpt lat='37.003' lon='127.00402'><time>2026-06-14T00:06:00Z</time></trkpt>
        </trkseg></trk></gpx>
        """
        try Data(gpx.utf8).write(to: root.appendingPathComponent("Synthetic-network-track.gpx"), options: .withoutOverwriting)
        try Data("Synthetic OSM-format data, not real streets or recorded travel. Select Synthetic fixture when importing. Ordered samples follow an L-shaped residential network; walking alternatives may use steps/other roads while driving respects the one-way. Every route remains inferred.\n".utf8)
            .write(to: root.appendingPathComponent("NETWORK_GROUND_TRUTH.txt"), options: .withoutOverwriting)
    }
}
