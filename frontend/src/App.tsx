const API_URL = import.meta.env.VITE_API_URL || ''

export default function App() {
  return (
    <main style={{ fontFamily: 'sans-serif', padding: '2rem' }}>
      <h1>spa-on-aws</h1>
      <p>Replace this with your application.</p>
      {API_URL && <p>API: <code>{API_URL}</code></p>}
    </main>
  )
}
